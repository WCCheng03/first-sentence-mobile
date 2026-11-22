import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/language_catalog.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('preset catalog lists seven unique languages', () {
    expect(kPresetLanguages, hasLength(7));
    expect(
      kPresetLanguages.map((language) => language.code).toSet(),
      hasLength(7),
    );
    expect(
      kPresetLanguages.map((language) => language.code),
      containsAll(const ['en', 'ja', 'ko', 'fr', 'de', 'es', 'zh']),
    );
  });

  test('presetLanguageName resolves known codes only', () {
    expect(presetLanguageName('ja'), '日语');
    expect(presetLanguageName('xx'), isNull);
  });

  test('bootstrap seeds the unified catalog from imported content', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final library = LearningLibraryRepository(db);
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [_catalogPack()]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
    await library.savePlan(
      materialIds: const ['catalog.source'],
      languageCode: 'en',
      dailyNewCount: 5,
    );

    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);

    await container.read(learningBootstrapProvider.future);

    final repository = container.read(learningLanguageRepositoryProvider);
    final languages = await repository.listLanguages();
    expect(languages.map((language) => language.code), contains('en'));
  });
}

LearningPack _catalogPack() => LearningPack(
  id: 'catalog.source',
  version: 3,
  title: 'Catalog source',
  language: const LearningLanguage(code: 'en', name: 'English'),
  words: const [
    LearningWord(
      id: 'catalog.apple',
      headword: 'apple',
      senseKey: 'fruit',
      definitions: ['苹果'],
      forms: [LearningForm(key: 'base', text: 'apple')],
      questions: [
        LearningQuestion(
          id: 'catalog.apple.general',
          type: LearningQuestionType.choice,
          stem: 'Apple?',
          options: ['苹果', '香蕉'],
          answers: ['苹果'],
        ),
        LearningQuestion(
          id: 'catalog.apple.base',
          type: LearningQuestionType.fillBlank,
          stem: 'I eat an ___.',
          formKey: 'base',
          answers: ['apple'],
        ),
        LearningQuestion(
          id: 'catalog.apple.base.two',
          type: LearningQuestionType.dictation,
          stem: '听写：苹果',
          formKey: 'base',
          answers: ['apple'],
        ),
      ],
    ),
  ],
);
