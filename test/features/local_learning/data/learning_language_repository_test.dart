import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_language_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_language_errors.dart';

final DateTime _now = DateTime.utc(2026, 10, 28, 8);

void main() {
  late AppDatabase db;
  late LearningLanguageRepository repository;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = LearningLanguageRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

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

  Future<void> insertPack(
    String id, {
    String code = 'en',
    String name = '英语',
    bool builtin = false,
  }) async {
    await db
        .into(db.learningPacks)
        .insert(
          LearningPacksCompanion.insert(
            id: id,
            version: 1,
            title: 'sample',
            languageCode: code,
            languageName: name,
            contentHash: 'hash-$id',
            isBuiltin: Value(builtin),
            createdAt: _now,
            updatedAt: _now,
          ),
        );
  }

  Future<void> insertWord(String code, String domain, String headword) async {
    await db
        .into(db.canonicalWords)
        .insert(
          CanonicalWordsCompanion.insert(
            key: canonicalWordKey(
              languageCode: code,
              headword: headword,
              senseKey: 'sense-1',
            ),
            languageCode: code,
            headword: headword,
            senseKey: 'sense-1',
            definitionsJson: '[]',
          ),
        );
  }

  Future<void> insertPlan(String languageCode, String domain) async {
    await db
        .into(db.learningPlans)
        .insert(
          LearningPlansCompanion.insert(
            id: 'plan.one',
            languageCode: languageCode,
            dailyNewCount: const Value(10),
            singleton: const Value(1),
            createdAt: _now,
            updatedAt: _now,
          ),
        );
  }

  Future<void> updatePlanLanguage(String languageCode) {
    return (db.update(db.learningPlans)
          ..where((row) => row.id.equals('plan.one')))
        .write(LearningPlansCompanion(languageCode: Value(languageCode)));
  }

  Future<void> insertReview(
    String planId,
    String wordKey, {
    String id = 'review.one',
  }) {
    return db
        .into(db.reviewEvents)
        .insert(
          ReviewEventsCompanion.insert(
            id: id,
            planId: planId,
            canonicalWordKey: wordKey,
            rating: 'good',
            reviewedAt: _now,
            algorithmVersion: 'fsrs',
            elapsedDays: 0,
            scheduledDays: 1,
            stability: 1,
            difficulty: 5,
            cardPhase: 'review',
            lapses: 0,
            reps: 1,
            totalReviews: 1,
          ),
        );
  }

  group('listLanguageSummaries', () {
    test('orders by name and counts resource materials, not domains', () async {
      await insertLanguage('ja', '日语');
      await insertLanguage('en', '英语');
      await insertPack('pack.en.1');
      await insertPack('pack.en.2');

      final summaries = await repository.listLanguageSummaries();

      expect(summaries.map((summary) => summary.language.code).toList(), [
        'ja',
        'en',
      ]);
      expect(summaries.map((summary) => summary.materialCount).toList(), [
        0,
        2,
      ]);
    });

    test('returns an empty list for an empty catalog', () async {
      expect(await repository.listLanguageSummaries(), isEmpty);
    });
  });

  group('add and rename', () {
    test('seedFromLibrary seeds English into an empty catalog', () async {
      await repository.seedFromLibrary();

      final languages = await repository.listLanguages();
      expect(languages, hasLength(1));
      expect(languages.single.code, 'en');
      expect(languages.single.name, '英语');
      expect(languages.single.nativeName, 'English');
    });

    test('seedFromLibrary does not restore deleted English', () async {
      await repository.seedFromLibrary();
      await repository.deleteLanguage('en');

      await repository.seedFromLibrary();

      expect(await repository.listLanguages(), isEmpty);
    });
    test('addLanguage inserts only the language row', () async {
      await repository.addLanguage(code: 'fr', name: '法语');

      final languages = await repository.listLanguages();
      expect(languages.single.code, 'fr');
    });

    test('addLanguage rejects duplicate code or display name', () async {
      await insertLanguage('en', '英语');

      await expectLater(
        repository.addLanguage(code: 'en', name: 'English'),
        throwsA(
          isA<LearningLanguageException>().having(
            (error) => error.kind,
            'kind',
            LearningLanguageErrorKind.duplicate,
          ),
        ),
      );
      await expectLater(
        repository.addLanguage(code: 'de', name: ' 英语 '),
        throwsA(
          isA<LearningLanguageException>().having(
            (error) => error.kind,
            'kind',
            LearningLanguageErrorKind.duplicate,
          ),
        ),
      );
    });

    test('renameLanguage changes the display name only', () async {
      await insertLanguage('en', '英语');
      await db
          .into(db.chatSessions)
          .insert(
            ChatSessionsCompanion.insert(
              id: 'session.one',
              spaceId: 'guest',
              title: '对话 1',
              mode: 'structured',
              languageCode: const Value('en'),
              languageName: const Value('英语'),
              voiceSnapshotJson: '{}',
              autoPlay: true,
              status: 'active',
              createdAt: _now,
              updatedAt: _now,
            ),
          );

      await repository.renameLanguage(code: 'en', name: 'English');

      final languages = await repository.listLanguages();
      expect(languages.single.code, 'en');
      expect(languages.single.name, 'English');
      final session = await (db.select(
        db.chatSessions,
      )..where((row) => row.id.equals('session.one'))).getSingle();
      expect(session.languageName, 'English');
    });

    test(
      'seedFromLibrary registers pack languages and is idempotent',
      () async {
        await insertPack('pack.en', code: 'en', name: '英语');

        await repository.seedFromLibrary();
        await repository.seedFromLibrary();

        final languages = await repository.listLanguages();
        expect(languages, hasLength(1));
        expect(languages.single.code, 'en');
        expect(languages.single.name, '英语');
      },
    );

    test('seedFromLibrary never clobbers renamed display names', () async {
      await insertPack('pack.en', code: 'en', name: '英语');
      await repository.seedFromLibrary();

      await repository.renameLanguage(code: 'en', name: 'English');
      await repository.seedFromLibrary();

      final languages = await repository.listLanguages();
      expect(languages.single.name, 'English');
    });
  });

  group('deletion guards and cascades', () {
    setUp(() async {
      await insertLanguage('en', '英语');
      await insertLanguage('es', '西班牙语');
      await insertWord('en', '商务', 'meeting');
      await insertPlan('en', '商务');
    });

    test(
      'deleteLanguage is blocked while the plan uses the language',
      () async {
        await expectLater(
          repository.deleteLanguage('en'),
          throwsA(
            isA<LearningLanguageException>().having(
              (error) => error.kind,
              'kind',
              LearningLanguageErrorKind.planInUse,
            ),
          ),
        );
        expect(await repository.listLanguages(), hasLength(2));
      },
    );

    test(
      'force delete preserves the current plan and clears its material joins',
      () async {
        await insertPack('pack.en');
        await db
            .into(db.learningPlanMaterials)
            .insert(
              LearningPlanMaterialRow(planId: 'plan.one', packId: 'pack.en'),
            );

        await repository.deleteLanguage('en', force: true);

        final plan = await (db.select(
          db.learningPlans,
        )..where((row) => row.id.equals('plan.one'))).getSingle();
        expect(plan.languageCode, 'en');
        expect(await db.select(db.learningPlanMaterials).get(), isEmpty);
        expect(await db.select(db.learningPacks).get(), isEmpty);
        expect(await db.select(db.canonicalWords).get(), isEmpty);
        expect(
          await repository.listLanguages().then(
            (languages) => languages.map((language) => language.code),
          ),
          ['es'],
        );
      },
    );

    test(
      'deleteLanguage without force reports the affected word count',
      () async {
        await updatePlanLanguage('es');

        await expectLater(
          repository.deleteLanguage('en'),
          throwsA(
            isA<LearningLanguageException>()
                .having(
                  (error) => error.kind,
                  'kind',
                  LearningLanguageErrorKind.wordsExist,
                )
                .having((error) => error.wordCount, 'wordCount', 1),
          ),
        );
        expect(await repository.listLanguages(), hasLength(2));
        expect(
          await (db.select(
            db.canonicalWords,
          )..where((row) => row.languageCode.equals('en'))).get(),
          hasLength(1),
        );
      },
    );

    test('deleteLanguage force clears words and progress', () async {
      await updatePlanLanguage('es');
      await insertReview(
        'plan.one',
        canonicalWordKey(
          languageCode: 'en',
          headword: 'meeting',
          senseKey: 'sense-1',
        ),
      );

      await repository.deleteLanguage('en', force: true);

      expect(
        await repository.listLanguages().then(
          (languages) => languages.map((language) => language.code),
        ),
        ['es'],
      );
      expect(
        await (db.select(
          db.canonicalWords,
        )..where((row) => row.languageCode.equals('en'))).get(),
        isEmpty,
      );
      expect(
        await (db.select(db.reviewEvents)..where(
              (row) => row.canonicalWordKey.isIn([
                canonicalWordKey(
                  languageCode: 'en',
                  headword: 'meeting',
                  senseKey: 'sense-1',
                ),
              ]),
            ))
            .get(),
        isEmpty,
      );
    });

    test(
      'deleteLanguage force removes non-builtin packs and never re-seeds them',
      () async {
        await updatePlanLanguage('es');
        await insertPack('pack.en');
        await insertReview(
          'plan.one',
          canonicalWordKey(
            languageCode: 'en',
            headword: 'meeting',
            senseKey: 'sense-1',
          ),
        );

        await repository.deleteLanguage('en', force: true);

        expect(
          await repository.listLanguages().then(
            (languages) => languages.map((language) => language.code),
          ),
          ['es'],
        );
        expect(
          await (db.select(
            db.learningPacks,
          )..where((row) => row.languageCode.equals('en'))).get(),
          isEmpty,
        );

        // Bootstrap re-seeding must not bring the deleted language back.
        await repository.seedFromLibrary();
        expect(
          await repository.listLanguages().then(
            (languages) => languages.map((language) => language.code),
          ),
          ['es'],
        );
      },
    );

    test('deleteLanguage is blocked while builtin material exists', () async {
      await updatePlanLanguage('es');
      await insertPack('pack.builtin', builtin: true);

      await expectLater(
        repository.deleteLanguage('en'),
        throwsA(
          isA<LearningLanguageException>().having(
            (error) => error.kind,
            'kind',
            LearningLanguageErrorKind.builtinContent,
          ),
        ),
      );
      await expectLater(
        repository.deleteLanguage('en', force: true),
        throwsA(
          isA<LearningLanguageException>().having(
            (error) => error.kind,
            'kind',
            LearningLanguageErrorKind.builtinContent,
          ),
        ),
      );

      expect(
        await repository.listLanguages().then(
          (languages) => languages.map((language) => language.code),
        ),
        contains('en'),
      );
      expect(await (db.select(db.learningPacks)).get(), hasLength(1));
    });
  });

  group('catalog transfer', () {
    test('snapshotCatalog preserves catalog records', () async {
      await insertLanguage('en', 'English', nativeName: 'English');
      await insertLanguage('es', 'Español');

      final catalog = await repository.snapshotCatalog();

      expect(catalog.languages, <Map<String, Object?>>[
        <String, Object?>{
          'code': 'en',
          'name': 'English',
          'nativeName': 'English',
        },
        <String, Object?>{'code': 'es', 'name': 'Español'},
      ]);
    });

    test('replaceCategory restores into an empty catalog', () async {
      await insertLanguage('en', 'English', nativeName: 'English');
      await insertPack('pack.en');
      await insertWord('en', 'Business', 'meeting');
      await insertPlan('en', 'Business');

      await repository.restoreCatalog(
        catalog: const TransferLanguageCatalog(
          languages: <Map<String, Object?>>[
            <String, Object?>{'code': 'es', 'name': 'Español'},
          ],
        ),
        mode: TransferConflictMode.replaceCategory,
        learningWillReplace: true,
      );

      final catalog = await repository.snapshotCatalog();
      expect(catalog.languages, <Map<String, Object?>>[
        <String, Object?>{'code': 'es', 'name': 'Español'},
      ]);
    });

    test('replaceCategory is blocked while learning content stays', () async {
      await insertLanguage('en', 'English', nativeName: 'English');
      await insertPack('pack.en');
      await insertPlan('en', 'Business');
      final before = await repository.snapshotCatalog();

      await expectLater(
        repository.restoreCatalog(
          catalog: const TransferLanguageCatalog(
            languages: <Map<String, Object?>>[
              <String, Object?>{'code': 'es', 'name': 'Español'},
            ],
          ),
          mode: TransferConflictMode.replaceCategory,
          learningWillReplace: false,
        ),
        throwsA(
          isA<LearningLanguageException>().having(
            (error) => error.kind,
            'kind',
            LearningLanguageErrorKind.planInUse,
          ),
        ),
      );

      final after = await repository.snapshotCatalog();
      expect(after.languages, before.languages);
    });

    test('restoreCatalog rejects invalid payloads before writing', () async {
      await insertLanguage('en', 'English', nativeName: 'English');
      final before = await repository.snapshotCatalog();

      await expectLater(
        repository.restoreCatalog(
          catalog: const TransferLanguageCatalog(
            languages: <Map<String, Object?>>[
              <String, Object?>{
                'code': 'fr',
                'name': 'Français',
                'unsupported': true,
              },
            ],
          ),
          mode: TransferConflictMode.replaceCategory,
          learningWillReplace: false,
        ),
        throwsA(isA<ConfigTransferFormatException>()),
      );
      final after = await repository.snapshotCatalog();
      expect(after.languages, before.languages);
    });
  });
}
