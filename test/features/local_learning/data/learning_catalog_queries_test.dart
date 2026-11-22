import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_catalog_queries.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_language_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_plan_context.dart';

final DateTime _now = DateTime.utc(2026, 11, 17, 8);

void main() {
  late AppDatabase db;
  late LearningLibraryRepository library;
  late LearningCatalogQueries queries;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    library = LearningLibraryRepository(db);
    queries = LearningCatalogQueries(
      db,
      library,
      LearningLanguageRepository(db),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertPack(
    String id, {
    String languageCode = 'en',
    String languageName = 'English',
  }) async {
    await db
        .into(db.learningPacks)
        .insert(
          LearningPacksCompanion.insert(
            id: id,
            version: 1,
            title: 'Pack $id',
            languageCode: languageCode,
            languageName: languageName,
            contentHash: 'hash-$id',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
  }

  Future<void> insertLanguage(
    String code,
    String name, {
    String? nativeName,
  }) async {
    await db
        .into(db.learningLanguages)
        .insert(
          LearningLanguagesCompanion.insert(
            code: code,
            name: name,
            nativeName: Value(nativeName),
            createdAt: _now,
            updatedAt: _now,
          ),
        );
  }

  test('watchCurrentPlan emits after a plan save', () async {
    await insertPack('pack.en');
    final iterator = StreamIterator<LearningPlan?>(queries.watchCurrentPlan());
    addTearDown(iterator.cancel);

    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, isNull);

    await library.savePlan(
      languageCode: 'en',
      materialIds: const ['pack.en'],
      dailyNewCount: 17,
    );

    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current?.materialIds, const ['pack.en']);
    expect(iterator.current?.dailyNewCount, 17);
  });

  test(
    'watchCurrentPlanContext marks missing material selection invalid',
    () async {
      await insertPack('pack.en');
      await library.savePlan(
        languageCode: 'en',
        materialIds: const ['pack.en'],
        dailyNewCount: 12,
      );
      final iterator = StreamIterator<LearningPlanContext?>(
        queries.watchCurrentPlanContext(),
      );
      addTearDown(iterator.cancel);

      expect(await iterator.moveNext(), isTrue);
      expect(iterator.current?.hasValidMaterials, isTrue);
      expect(iterator.current?.materials.map((material) => material.id), const [
        'pack.en',
      ]);

      await library.deleteSource('pack.en');

      expect(await iterator.moveNext(), isTrue);
      expect(iterator.current?.plan.materialIds, isEmpty);
      expect(iterator.current?.hasValidMaterials, isFalse);
    },
  );

  test('watchResourceMaterials emits added pack and language filter', () async {
    final iterator = StreamIterator<List<ResourceMaterialSummary>>(
      queries.watchResourceMaterials(languageCode: 'en'),
    );
    addTearDown(iterator.cancel);

    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, isEmpty);

    await insertPack('pack.en');
    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current.map((material) => material.id), const ['pack.en']);

    await insertPack('pack.ja', languageCode: 'ja', languageName: 'Japanese');
    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current.map((material) => material.id), const ['pack.en']);
  });

  test('watchLanguages emits after a language row is written', () async {
    final iterator = StreamIterator<List<LearningLanguage>>(
      queries.watchLanguages(),
    );
    addTearDown(iterator.cancel);

    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, isEmpty);

    await insertLanguage('ja', 'Japanese', nativeName: '日本語');

    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current.single.code, 'ja');
    expect(iterator.current.single.name, 'Japanese');
    expect(iterator.current.single.nativeName, '日本語');
  });

  test('watchLanguageSummaries survives an empty catalog', () async {
    final iterator = StreamIterator<List<LearningLanguageSummary>>(
      queries.watchLanguageSummaries(),
    );
    addTearDown(iterator.cancel);

    expect(await iterator.moveNext(), isTrue);
    expect(iterator.current, same(const <LearningLanguageSummary>[]));
  });
}
