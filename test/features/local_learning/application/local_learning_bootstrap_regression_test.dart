import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/bundled_learning_resources.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_backup_service.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_language_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/backup_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/merge_planner.dart';

final DateTime _now = DateTime.utc(2026, 10, 23, 8);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late LearningLibraryRepository library;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    library = LearningLibraryRepository(db, clock: FixedLearningClock(_now));
  });

  test(
    'fresh provider bootstrap seeds bundled resources but not a plan',
    () async {
      final container = _container(db);
      addTearDown(container.dispose);

      await _readLearningProviders(container);

      expect(await library.currentPlan(), isNull);
      expect(
        await library.listPacks(),
        hasLength(bundledLearningResources.length),
      );
      expect(await _seedMarker(db), isNotNull);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'provider bootstrap seeds the language catalog from imported packs',
    () async {
      await db
          .into(db.learningPacks)
          .insert(
            LearningPacksCompanion.insert(
              id: 'bootstrap.language.pack',
              version: 1,
              title: 'Bootstrap language pack',
              languageCode: 'en',
              languageName: 'English',
              contentHash: 'bootstrap-language-hash',
              createdAt: _now,
              updatedAt: _now,
            ),
          );
      final languages = LearningLanguageRepository(
        db,
        clock: FixedLearningClock(_now),
      );
      expect(await languages.listLanguages(), isEmpty);
      final container = _container(db);
      addTearDown(container.dispose);

      await container.read(learningBootstrapProvider.future);

      expect(
        (await languages.listLanguages()).map((language) => language.code),
        contains('en'),
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test('restored empty plan stays empty after provider re-bootstrap', () async {
    final container = _container(db);
    addTearDown(container.dispose);

    await _readLearningProviders(container);
    await _restore(db, _backup(sources: const [], plan: null));

    final result = await _invalidateAndReadLearningProviders(
      container,
      expectedPlanId: null,
    );

    expect(result.home, isNull);
    expect(result.packs, hasLength(bundledLearningResources.length));
    expect(await library.currentPlan(), isNull);
    expect(
      await library.listPacks(),
      hasLength(bundledLearningResources.length),
    );
    expect(await _seedMarker(db), isNotNull);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('restore preserves a normal imported source and plan', () async {
    final container = _container(db);
    addTearDown(container.dispose);

    await _readLearningProviders(container);
    final backup = _backup(
      sources: [
        _pack(id: 'backup.source', wordId: 'backup.word', headword: 'travel'),
      ],
      plan: _plan(),
    );

    await _restore(db, backup);
    final result = await _invalidateAndReadLearningProviders(
      container,
      expectedPlanId: backup.plan!.id,
    );

    expect(result.home!.plan.id, backup.plan!.id);
    expect(result.packs.map((pack) => pack.id), contains('backup.source'));
    expect(result.packs, hasLength(bundledLearningResources.length + 1));
    expect(
      (await library.loadPack('backup.source'))!.words.single.id,
      'backup.word',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));

  test(
    'production bootstrap leaves the v3 reset notice for the data screen',
    () async {
      await db
          .into(db.syncState)
          .insert(SyncStateCompanion.insert(key: learningV3ResetNoticeKey));
      final container = _container(db);
      addTearDown(container.dispose);

      await _readLearningProviders(container);

      final row =
          await (db.select(db.syncState)
                ..where((table) => table.key.equals(learningV3ResetNoticeKey)))
              .getSingleOrNull();
      expect(row, isNotNull);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

ProviderContainer _container(AppDatabase db) {
  return ProviderContainer(
    overrides: [appDatabaseProvider.overrideWithValue(db)],
  );
}

Future<void> _readLearningProviders(ProviderContainer container) async {
  await container.read(learningBootstrapProvider.future);
  await container.read(learningHomeReadyProvider.future);
  await container.read(learningResourceMaterialsProvider.future);
}

Future<({LearningHomeData? home, List<LearningPackSummary> packs})>
_invalidateAndReadLearningProviders(
  ProviderContainer container, {
  required String? expectedPlanId,
}) async {
  container.invalidate(learningBootstrapProvider);
  container.invalidate(learningPlanContextProvider);
  container.invalidate(learningHomeProvider);
  container.invalidate(learningResourceMaterialsProvider);
  // Bundled resources are regenerated on bootstrap now that the asset
  // databases no longer store questions, so wait for bootstrap instead of
  // relying on the short polling window below.
  await container.read(learningBootstrapProvider.future);
  for (var attempt = 0; attempt < 100; attempt++) {
    final home = container.read(learningHomeProvider);
    if (!home.isLoading && home.value?.plan.id == expectedPlanId) {
      break;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  container.invalidate(learningHomeReadyProvider);
  return (
    home: await container.read(learningHomeReadyProvider.future),
    packs: await container.read(learningResourceMaterialsProvider.future),
  );
}

Future<void> _restore(AppDatabase db, LearningBackup backup) {
  return LearningBackupService(
    database: db,
    gateway: _NoopDeviceFileGateway(),
    clock: FixedLearningClock(_now),
  ).restore(backup: backup, mode: RestoreMode.replaceAll).then((_) {});
}

Future<SyncStateData?> _seedMarker(AppDatabase db) {
  return (db.select(db.syncState)
        ..where((row) => row.key.equals(bundledResourcesSeededKey)))
      .getSingleOrNull();
}

LearningBackup _backup({
  required List<LearningPack> sources,
  required LearningPlan? plan,
}) {
  return LearningBackup(
    createdAt: _now,
    appVersion: '1.0.0-test',
    sources: sources,
    canonicalWords: buildCanonicalWords([
      for (final source in sources)
        for (final word in source.words)
          SourceWord(
            packId: source.id,
            languageCode: source.language.code,
            word: word,
          ),
    ]),
    plan: plan,
    reviewEvents: const [],
    attempts: const [],
    dailyItems: const [],
    questionProgress: const [],
  );
}

LearningPack _pack({
  required String id,
  required String wordId,
  required String headword,
}) {
  return _hashPack(
    LearningPack(
      id: id,
      version: 1,
      title: 'Pack $id',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: [
        LearningWord(
          id: wordId,
          headword: headword,
          senseKey: 'definition',
          definitions: const ['definition'],
          forms: [LearningForm(key: 'base', text: headword)],
          questions: [
            LearningQuestion(
              id: '$wordId.general',
              wordId: wordId,
              type: LearningQuestionType.dictation,
              stem: 'Spell the word.',
              answers: [headword],
            ),
            LearningQuestion(
              id: '$wordId.base.meaning',
              wordId: wordId,
              type: LearningQuestionType.choice,
              stem: 'Choose the meaning.',
              options: const ['definition', 'other'],
              answers: const ['definition'],
              formKey: 'base',
            ),
            LearningQuestion(
              id: '$wordId.base.spelling',
              wordId: wordId,
              type: LearningQuestionType.fillBlank,
              stem: 'Write the base form: ___',
              answers: [headword],
              formKey: 'base',
            ),
          ],
        ),
      ],
    ),
  );
}

LearningPack _hashPack(LearningPack pack) {
  return LearningPack(
    id: pack.id,
    version: pack.version,
    title: pack.title,
    description: pack.description,
    language: pack.language,
    words: pack.words,
    source: pack.source,
    contentHash: computeContentHash(pack),
  );
}

LearningPlan _plan() {
  return LearningPlan(
    id: 'backup.plan',
    languageCode: 'en',
    materialIds: const ['backup.source'],
    dailyNewCount: 5,
    createdAt: _now,
    updatedAt: _now,
  );
}

final class _NoopDeviceFileGateway implements DeviceFileGateway {
  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<PickedDeviceFile?> pickJsonFile() async => null;

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}
