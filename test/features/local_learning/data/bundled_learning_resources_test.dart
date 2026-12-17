import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/bundled_learning_resources.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_content_sqlite_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/generated_questions.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'bundled indexes match the assets and preserve generated choices',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final indexes = jsonDecode(
        await rootBundle.loadString(bundledDistractorIndexAsset),
      ) as Map<String, dynamic>;
      for (final resource in bundledLearningResources) {
        final asset = await rootBundle.load(resource.assetPath);
        final bytes = asset.buffer.asUint8List(
          asset.offsetInBytes,
          asset.lengthInBytes,
        );
        final index = indexes[resource.assetPath] as Map<String, dynamic>;
        expect(index['sha256'], sha256.convert(bytes).toString());
      }

      final resource = bundledLearningResources.first;
      final asset = await rootBundle.load(resource.assetPath);
      final decoded = await decodeLearningContentSqlite(
        asset.buffer.asUint8List(asset.offsetInBytes, asset.lengthInBytes),
        currentDatabaseSchemaVersion: db.schemaVersion,
      );
      final pack = validateLearningContentFile(decoded).packs.single;
      final index = indexes[resource.assetPath] as Map<String, dynamic>;
      final rows = (index['rows'] as List)
          .map((row) => List<int>.from(row as List))
          .toList();
      expect(rows, buildQuestionDistractorIndexes(pack));
      final cached = generateQuestionsForPack(pack, distractorIndexes: rows);
      final ranked = generateQuestionsForPack(pack);
      for (final (index, word) in cached.words.indexed) {
        expect(word.questions.first.id, ranked.words[index].questions.first.id);
        expect(
          word.questions.first.optionWords,
          ranked.words[index].questions.first.optionWords,
        );
      }
    },
  );

  test('bundled resources install once and remain builtin', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final library = LearningLibraryRepository(db);
    final service = BundledLearningResourcesService(
      bundle: rootBundle,
      library: library,
      currentDatabaseSchemaVersion: db.schemaVersion,
    );

    await service.ensureInstalled();

    final materials = await library.listResourceMaterials();
    expect(
      materials.map((material) => material.id),
      containsAll(bundledLearningResources.map((resource) => resource.packId)),
    );
    expect(materials, hasLength(bundledLearningResources.length));
    expect(materials.every((material) => material.isBuiltin), isTrue);
    expect(await library.hasBundledResourcesSeeded(), isTrue);
    expect(
      materials.map((material) => material.wordCount),
      everyElement(greaterThan(0)),
    );
    final storedWords = await db.select(db.sourceWords).get();
    expect(storedWords, isNotEmpty);
    expect(storedWords.every((row) => row.questionsJson != '[]'), isTrue);
    final choiceQuestions = await (db.select(
      db.canonicalQuestions,
    )..where((row) => row.type.equals('choice'))).get();
    expect(choiceQuestions, isNotEmpty);
    expect(choiceQuestions.every((row) => row.optionWordsJson != '[]'), isTrue);

    await service.ensureInstalled();
    expect(
      await library.listResourceMaterials(),
      hasLength(bundledLearningResources.length),
    );
    expect(await _markerCount(db, bundledResourcesSeededKey), 1);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('deleted bundled resources stay deleted until restored', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final library = LearningLibraryRepository(db);
    final service = BundledLearningResourcesService(
      bundle: rootBundle,
      library: library,
      currentDatabaseSchemaVersion: db.schemaVersion,
    );
    await service.ensureInstalled();
    final target = bundledLearningResources.first.packId;

    await library.deleteSource(target);
    await service.ensureInstalled();

    expect(
      (await library.listResourceMaterials()).map((item) => item.id),
      isNot(contains(target)),
    );
    expect(await library.dismissedBundledResourceIds(), contains(target));

    await service.restoreDismissedResources();

    expect(
      (await library.listResourceMaterials()).map((item) => item.id),
      contains(target),
    );
    expect(await library.dismissedBundledResourceIds(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('v1 installs receive the new bundled resource additions', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final library = LearningLibraryRepository(db);
    await library.ensureBuiltinSamples(
      samplePacks: [_testPack(bundledCet4HighFrequencyPackId)],
    );
    await _markSeeded(db, bundledResourcesSeededV1Key);
    final service = BundledLearningResourcesService(
      bundle: rootBundle,
      library: library,
      currentDatabaseSchemaVersion: db.schemaVersion,
    );

    await service.ensureInstalled();

    expect(
      await library.listResourceMaterials(),
      hasLength(bundledLearningResources.length),
    );
    expect(await library.hasBundledResourcesSeeded(), isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    'a restored empty v1 library receives bundled resources on upgrade',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final library = LearningLibraryRepository(db);
      await _markSeeded(db, bundledResourcesSeededV1Key);
      final service = BundledLearningResourcesService(
        bundle: rootBundle,
        library: library,
        currentDatabaseSchemaVersion: db.schemaVersion,
      );

      await service.ensureInstalled();

      expect(
        await library.listResourceMaterials(),
        hasLength(bundledLearningResources.length),
      );
      expect(await library.hasBundledResourcesSeeded(), isTrue);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'existing user libraries receive bundled resources without losing data',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final library = LearningLibraryRepository(db);
      await db
          .into(db.learningPacks)
          .insert(
            LearningPacksCompanion.insert(
              id: 'user.pack',
              version: 1,
              title: 'User pack',
              languageCode: 'en',
              languageName: 'English',
              contentHash: 'user-hash',
              createdAt: DateTime.utc(2026, 1, 1),
              updatedAt: DateTime.utc(2026, 1, 1),
            ),
          );
      // Simulate an installation that already recorded completion but never
      // materialized the built-in rows.
      await _markSeeded(db, bundledResourcesSeededKey);

      final service = BundledLearningResourcesService(
        bundle: rootBundle,
        library: library,
        currentDatabaseSchemaVersion: db.schemaVersion,
      );
      await service.ensureInstalled();

      final materials = await library.listResourceMaterials();
      expect(materials, hasLength(bundledLearningResources.length + 1));
      expect(materials.map((item) => item.id), contains('user.pack'));
      expect(
        materials.where((item) => item.isBuiltin),
        hasLength(bundledLearningResources.length),
      );
      expect(await library.hasBundledResourcesSeeded(), isTrue);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

LearningPack _testPack(String id) {
  return LearningPack(
    id: id,
    version: 1,
    title: 'Test bundled pack',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: const [
      LearningWord(
        id: 'test.word',
        headword: 'test',
        senseKey: 'test',
        definitions: ['测试'],
        forms: [LearningForm(key: 'base', text: 'test')],
        questions: [
          LearningQuestion(
            id: 'test.general',
            type: LearningQuestionType.dictation,
            stem: 'Spell test.',
            answers: ['test'],
          ),
          LearningQuestion(
            id: 'test.base',
            type: LearningQuestionType.fillBlank,
            stem: 'Write the base form: ___',
            formKey: 'base',
            answers: ['test'],
          ),
          LearningQuestion(
            id: 'test.base.two',
            type: LearningQuestionType.dictation,
            stem: 'Spell the base form: ___',
            formKey: 'base',
            answers: ['test'],
          ),
        ],
      ),
    ],
  );
}

Future<void> _markSeeded(AppDatabase db, String key) {
  return db
      .into(db.syncState)
      .insert(
        SyncStateCompanion.insert(
          key: key,
          value: const Value('done'),
          updatedAt: Value(DateTime.utc(2026, 12, 14)),
        ),
      );
}

Future<int> _markerCount(AppDatabase db, String key) async {
  final row = await (db.select(
    db.syncState,
  )..where((item) => item.key.equals(key))).getSingleOrNull();
  return row == null ? 0 : 1;
}
