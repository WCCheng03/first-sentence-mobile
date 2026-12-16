import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_language_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_backup_service.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/backup_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/daily_learning_scheduler.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_reminder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/merge_planner.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

final DateTime _t0 = DateTime.utc(2026, 10, 22, 8);
final DateTime _now = DateTime.utc(2026, 10, 22, 12);

void main() {
  late AppDatabase db;
  late LearningLibraryRepository library;
  late StudyRepository study;
  late _FakeDeviceFileGateway gateway;
  late LearningBackupService service;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    library = LearningLibraryRepository(db, clock: FixedLearningClock(_t0));
    study = StudyRepository(db, clock: FixedLearningClock(_now));
    gateway = _FakeDeviceFileGateway();
    service = LearningBackupService(
      database: db,
      gateway: gateway,
      studyRepository: study,
      clock: FixedLearningClock(_now),
      appVersion: '1.0.0-test',
    );
  });

  test('complete backup preserves history for orphaned word keys', () async {
    final seeded = await _seedSingle(library, study);
    const orphanKey = 'word.orphan';
    await _insertDailyItem(db, seeded.plan, orphanKey);
    await db
        .into(db.reviewEvents)
        .insert(
          ReviewEventRow(
            id: 'review.orphan',
            planId: seeded.plan.id,
            canonicalWordKey: orphanKey,
            rating: LearningRating.good.wire,
            reviewedAt: _t0,
            algorithmVersion: 'fsrs-2.0.1',
            elapsedDays: 0,
            scheduledDays: 1,
            stability: 2.5,
            difficulty: 4.2,
            cardPhase: 'review',
            reps: 1,
            lapses: 0,
            totalReviews: 1,
          ),
        );

    final backup = decodeLearningBackup(await service.buildBackup(now: _now));
    expect(backup.plan, isNotNull);
    expect(
      backup.dailyItems.map((item) => item.canonicalWordKey),
      contains(orphanKey),
    );
    expect(
      backup.reviewEvents.map((event) => event.canonicalWordKey),
      contains(orphanKey),
    );

    await service.restore(backup: backup, mode: RestoreMode.replaceAll);

    expect(
      (await db.select(db.dailyItems).get()).map((row) => row.canonicalWordKey),
      contains(orphanKey),
    );
    expect(
      (await db.select(db.reviewEvents).get()).map(
        (row) => row.canonicalWordKey,
      ),
      contains(orphanKey),
    );
  });

  test(
    'complete backup keeps plan and history after its last source is deleted',
    () async {
      final seeded = await _seedSingle(library, study);
      await _insertDailyItem(db, seeded.plan, seeded.key);
      await library.deleteSource('local.pack');

      final backup = decodeLearningBackup(await service.buildBackup(now: _now));

      expect(backup.plan, isNotNull);
      expect(backup.plan!.id, seeded.plan.id);
      expect(backup.plan!.materialIds, isEmpty);
      expect(backup.reviewEvents, isNotEmpty);
      expect(backup.dailyItems, isNotEmpty);
    },
  );

  test('restore keeps bundled source IDs marked as builtin', () async {
    final pack = _pack(
      bundledPepGrade3UpperPackId,
      wordId: 'builtin.en.test.word',
    );
    await library.ensureBuiltinSamples(samplePacks: [pack]);
    final backup = decodeLearningBackup(await service.buildBackup(now: _now));

    await service.restore(backup: backup, mode: RestoreMode.replaceAll);

    final restored = (await db.select(db.learningPacks).get()).single;
    expect(restored.id, pack.id);
    expect(restored.isBuiltin, isTrue);
  });

  test('backup export round-trips v6 canonical data and shares it', () async {
    final seeded = await _seedSingle(library, study);
    await db
        .into(db.learningReminderSettings)
        .insertOnConflictUpdate(
          LearningReminderSettingsCompanion.insert(
            id: 'current',
            enabled: const Value(true),
            minuteOfDay: const Value(435),
            updatedAt: Value(_now),
          ),
        );
    await _insertAttempt(db, seeded.plan, seeded.key, seeded.questionKey);
    await _insertDailyItem(db, seeded.plan, seeded.key);
    await _insertQuestionProgress(
      db,
      seeded.plan,
      seeded.key,
      seeded.questionKey,
    );

    final bytes = await service.exportBackup(now: _now);
    final backup = decodeLearningBackup(utf8.decode(bytes));

    expect(backup.schemaVersion, 10);
    expect(backup.reminder.enabled, isTrue);
    expect(backup.reminder.minuteOfDay, 435);
    // The export carries the language catalog captured at export time.
    expect(backup.languages.map((language) => language.code), contains('en'));
    expect(backup.createdAt, _now);
    expect(backup.appVersion, '1.0.0-test');
    expect(backup.sources.single.id, 'local.pack');
    expect(backup.sources.single.words.single.senseKey, 'learning');
    expect(backup.sources.single.words.single.forms.single.key, 'base');
    expect(backup.canonicalWords.single.key, seeded.key);
    expect(backup.canonicalWords.single.senseKey, 'learning');
    expect(backup.plan!.id, seeded.plan.id);
    expect(backup.plan!.languageCode, 'en');
    expect(backup.plan!.materialIds, ['local.pack']);
    expect(backup.reviewEvents, hasLength(1));
    expect(backup.reviewEvents.single.canonicalWordKey, seeded.key);
    expect(backup.attempts.single.id, 'attempt.local');
    expect(backup.attempts.single.canonicalQuestionKey, seeded.questionKey);
    expect(backup.dailyItems.single.canonicalWordKey, seeded.key);
    expect(
      backup.questionProgress.single.canonicalQuestionKey,
      seeded.questionKey,
    );
    expect(gateway.shareCalls, 1);
    expect(gateway.sharedName, endsWith('.json'));
    expect(gateway.sharedBytes, bytes);

    final raw = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
    expect(raw.containsKey('cards'), isFalse);
    expect(raw.containsKey('packs'), isFalse);
    expect(raw.containsKey('plans'), isFalse);
    expect(raw.containsKey('settings'), isFalse);
    final canonicalWord =
        (raw['canonicalWords']! as List<Object?>).single!
            as Map<String, Object?>;
    expect(canonicalWord.containsKey('tags'), isFalse);
    expect(canonicalWord.containsKey('senseKey'), isTrue);
    expect(canonicalWord.containsKey('forms'), isTrue);
    expect(canonicalWord.containsKey('domain'), isFalse);
    expect(raw.containsKey('domains'), isFalse);
  });

  test('restore writes the backup reminder setting', () async {
    final incoming = _backup(
      sources: const [],
      plan: null,
      events: const [],
      reminder: const LearningReminderConfig(enabled: true, minuteOfDay: 390),
    );

    await service.restore(backup: incoming, mode: RestoreMode.replaceAll);

    final row = (await db.select(db.learningReminderSettings).get()).single;
    expect(row.enabled, isTrue);
    expect(row.minuteOfDay, 390);
  });

  test(
    'generated questions and original content hash survive backup restore',
    () async {
      final emptyPack = LearningPack(
        id: 'gen.pack',
        version: 1,
        title: 'Generated',
        language: const LearningLanguage(code: 'en', name: 'English'),
        source: const LearningSourceMetadata(
          kind: 'dictionary-data',
          fileName: 'word.csv',
        ),
        words: [
          _emptyQuestionWord('gen.alpha', 'alpha', '甲'),
          _emptyQuestionWord('gen.beta', 'beta', '乙'),
        ],
      );
      final file = LearningContentFile(packs: [emptyPack]);
      final originalHash = validateLearningContentFile(file)
          .packs
          .single
          .contentHash;
      await library.applyContentImport(
        ContentImportPlan.fromPreview(await library.previewContentImport(file)),
      );
      final generated = await library.loadPack('gen.pack');
      expect(
        generated!.words.first.questions
            .firstWhere((q) => q.type == LearningQuestionType.choice)
            .optionWords,
        isNotEmpty,
      );

      final source = await service.buildBackup(now: _now);
      final decoded = decodeLearningBackup(source);
      expect(decoded.sources.single.contentHash, originalHash);
      await service.restore(backup: decoded, mode: RestoreMode.replaceAll);

      final restored = await library.loadPack('gen.pack');
      expect(restored!.contentHash, originalHash);
      expect(
        restored.words.first.questions
            .firstWhere((q) => q.type == LearningQuestionType.choice)
            .optionWords,
        isNotEmpty,
      );
      final reimport = await library.applyContentImport(
        ContentImportPlan.fromPreview(await library.previewContentImport(file)),
      );
      expect(reimport.noOpPackIds, ['gen.pack']);
    },
  );

  test(
    'generated questions for same-headword senses survive backup round trip',
    () async {
      final pack = LearningPack(
        id: 'gen.homograph',
        version: 1,
        title: 'Homographs',
        language: const LearningLanguage(code: 'en', name: 'English'),
        words: [
          _emptyQuestionWord(
            'gen.bank.one',
            'bank',
            '河岸',
            senseKey: 'river-edge',
          ),
          _emptyQuestionWord(
            'gen.bank.two',
            'bank',
            '银行',
            senseKey: 'financial',
          ),
        ],
      );
      final file = LearningContentFile(packs: [pack]);
      final originalHash = validateLearningContentFile(file)
          .packs
          .single
          .contentHash;
      await library.applyContentImport(
        ContentImportPlan.fromPreview(await library.previewContentImport(file)),
      );
      final generated = await library.loadPack('gen.homograph');
      final generatedIds = [
        for (final word in generated!.words)
          for (final question in word.questions) question.id,
      ];
      expect(generatedIds, hasLength(6));
      expect(generatedIds.every((id) => id.isNotEmpty), isTrue);
      expect(generatedIds.toSet(), hasLength(6));

      final source = await service.buildBackup(now: _now);
      final decoded = decodeLearningBackup(source);
      expect(decoded.sources.single.contentHash, originalHash);
      await service.restore(backup: decoded, mode: RestoreMode.replaceAll);

      final restored = await library.loadPack('gen.homograph');
      expect(restored!.contentHash, originalHash);
      final restoredIds = [
        for (final word in restored.words)
          for (final question in word.questions) question.id,
      ];
      expect(restoredIds.toSet(), hasLength(6));
      expect(restoredIds.toSet(), generatedIds.toSet());

      final reimport = await library.applyContentImport(
        ContentImportPlan.fromPreview(await library.previewContentImport(file)),
      );
      expect(reimport.noOpPackIds, ['gen.homograph']);
    },
  );

  test('learning backup excludes pronunciation cache metadata', () async {
    await _seedSingle(library, study);
    await db
        .into(db.pronunciationAudio)
        .insert(
          PronunciationAudioCompanion.insert(
            cacheKey: 'a' * 64,
            spokenText: 'study',
            languageCode: const Value('en'),
            voiceId: 'Mia',
            voiceFingerprint: 'fingerprint',
            relativePath: 'pronunciation/aa/${'a' * 64}.mp3',
            byteSize: 128,
            sha256: 'b' * 64,
            createdAt: _t0,
            lastUsedAt: _now,
          ),
        );

    final bytes = await service.exportBackup(now: _now);
    final rawJson = utf8.decode(bytes);

    expect(rawJson, isNot(contains('pronunciation_audio')));
    expect(rawJson, isNot(contains('pronunciationAudio')));
  });

  test(
    'selective backup exports only selected sources, words, and progress',
    () async {
      final first = _orderedPack('pack.one', headword: 'study');
      final second = _orderedPack('pack.two', headword: 'travel');
      await library.applyContentImport(
        ContentImportPlan.unchecked(
          LearningContentFile(packs: [first, second]),
        ),
      );
      final plan = await library.savePlan(
        materialIds: [first.id, second.id],
        languageCode: 'en',
        dailyNewCount: 7,
      );
      final words = {
        for (final word in await library.matchingWords(plan))
          word.headword: word,
      };
      final firstWord = words['study']!;
      final secondWord = words['travel']!;
      await study.rate(
        plan: plan,
        canonicalWordKey: firstWord.key,
        rating: LearningRating.good,
        reviewedAt: _t0,
      );
      await study.rate(
        plan: plan,
        canonicalWordKey: secondWord.key,
        rating: LearningRating.good,
        reviewedAt: _t0.add(const Duration(minutes: 1)),
      );
      await _insertAttempt(
        db,
        plan,
        firstWord.key,
        firstWord.questions.first.id,
      );
      await _insertDailyItem(db, plan, firstWord.key);
      await _insertDailyItem(db, plan, secondWord.key);
      await _insertQuestionProgress(
        db,
        plan,
        firstWord.key,
        firstWord.questions.first.id,
      );
      await _insertQuestionProgress(
        db,
        plan,
        secondWord.key,
        secondWord.questions.first.id,
      );

      await library.savePlan(
        materialIds: [first.id],
        languageCode: 'en',
        dailyNewCount: 7,
      );

      final backup = decodeLearningBackup(
        await service.buildBackup(now: _now, packIds: {first.id}),
      );

      expect(backup.sources.map((source) => source.id), [first.id]);
      expect(backup.canonicalWords.map((word) => word.key), [firstWord.key]);
      expect(
        backup.canonicalWords.single.sources.map((source) => source.packId),
        [first.id],
      );
      expect(backup.reviewEvents.map((event) => event.canonicalWordKey), [
        firstWord.key,
      ]);
      expect(backup.attempts.map((attempt) => attempt.canonicalWordKey), [
        firstWord.key,
      ]);
      expect(backup.dailyItems.map((item) => item.canonicalWordKey), [
        firstWord.key,
      ]);
      expect(
        backup.questionProgress.map((progress) => progress.canonicalWordKey),
        [firstWord.key],
      );
    },
  );

  test('backup can omit progress while retaining a matching plan', () async {
    final seeded = await _seedSingle(library, study);
    await _insertAttempt(db, seeded.plan, seeded.key, seeded.questionKey);
    await _insertDailyItem(db, seeded.plan, seeded.key);
    await _insertQuestionProgress(
      db,
      seeded.plan,
      seeded.key,
      seeded.questionKey,
    );

    final backup = decodeLearningBackup(
      await service.buildBackup(
        now: _now,
        packIds: {'local.pack'},
        includeProgress: false,
      ),
    );

    expect(backup.sources.single.id, 'local.pack');
    expect(backup.canonicalWords.single.key, seeded.key);
    expect(backup.plan?.id, seeded.plan.id);
    expect(backup.reviewEvents, isEmpty);
    expect(backup.attempts, isEmpty);
    expect(backup.dailyItems, isEmpty);
    expect(backup.questionProgress, isEmpty);
  });

  test(
    'backup omits the plan when no selected source matches its language',
    () async {
      await _seedSingle(library, study);
      final chinesePack = _pack(
        'zh.pack',
        wordId: 'zh.pack.word',
        language: const LearningLanguage(code: 'zh', name: 'Chinese'),
      );
      await library.applyContentImport(
        ContentImportPlan.unchecked(LearningContentFile(packs: [chinesePack])),
      );

      final backup = decodeLearningBackup(
        await service.buildBackup(now: _now, packIds: {'zh.pack'}),
      );

      expect(backup.sources.single.id, 'zh.pack');
      expect(backup.plan, isNull);
      expect(backup.reviewEvents, isEmpty);
    },
  );

  test('backup catalog is opt-in for unified learning sections', () async {
    await _seedSingle(library, study);

    final selective = decodeLearningBackup(
      await service.buildBackup(now: _now),
    );
    final complete = decodeLearningBackup(
      await service.buildBackup(now: _now, includeFullCatalog: true),
    );

    expect(selective.languages, isEmpty);
    expect(complete.languages.map((language) => language.code), contains('en'));
  });

  test('backup export carries mastered words', () async {
    final seeded = await _seedSingle(library, study);
    final store = MasteredWordStore(db);
    await store.markMastered(
      canonicalWordKey: seeded.key,
      languageCode: 'en',
      masteredAt: _t0,
    );

    final backup = decodeLearningBackup(await service.buildBackup(now: _now));

    expect(backup.schemaVersion, 10);
    expect(backup.masteredWords, hasLength(1));
    expect(backup.masteredWords.single.canonicalWordKey, seeded.key);
    expect(backup.masteredWords.single.masteredAt.toUtc(), _t0);
  });

  test(
    'restore keeps local mastered marks on merge and replaces them on replace',
    () async {
      final seeded = await _seedSingle(library, study);
      final store = MasteredWordStore(db);
      await store.markMastered(
        canonicalWordKey: seeded.key,
        languageCode: 'en',
        masteredAt: _t0,
      );
      final backup = decodeLearningBackup(await service.buildBackup(now: _now));
      // Simulate another device's newer mark before the merge restore.
      await store.unmarkMastered(seeded.key);
      await store.markMastered(
        canonicalWordKey: seeded.key,
        languageCode: 'en',
        masteredAt: _t0.add(const Duration(hours: 5)),
      );

      await service.restoreLearning(
        backup: backup,
        mode: TransferConflictMode.mergeKeepLocal,
      );
      expect(
        (await db.select(db.masteredWords).get()).single.masteredAt.toUtc(),
        _t0.add(const Duration(hours: 5)),
        reason: 'merge keeps the local mark',
      );

      await service.restoreLearning(
        backup: backup,
        mode: TransferConflictMode.replaceCategory,
      );
      expect(
        (await db.select(db.masteredWords).get()).single.masteredAt.toUtc(),
        _t0,
        reason: 'replace adopts the backup mark',
      );
    },
  );
  for (final mode in [
    TransferConflictMode.mergeKeepLocal,
    TransferConflictMode.mergeUseImport,
  ]) {
    test(
      'restoreLearning ${mode.name} does not duplicate stable IDs',
      () async {
        final seeded = await _seedSingle(library, study);
        await _insertAttempt(db, seeded.plan, seeded.key, seeded.questionKey);
        await _insertDailyItem(db, seeded.plan, seeded.key);
        await _insertQuestionProgress(
          db,
          seeded.plan,
          seeded.key,
          seeded.questionKey,
        );
        final backup = decodeLearningBackup(
          await service.buildBackup(now: _now, includeFullCatalog: true),
        );
        final before = await _snapshotIds(db, library);

        await service.restoreLearning(backup: backup, mode: mode);

        expect(await _snapshotIds(db, library), before);
        expect(await db.select(db.learningPacks).get(), hasLength(1));
        expect(await db.select(db.reviewEvents).get(), hasLength(1));
        expect(await db.select(db.attempts).get(), hasLength(1));
        expect(await db.select(db.dailyItems).get(), hasLength(1));
        expect(await db.select(db.questionProgress).get(), hasLength(1));
      },
    );
  }

  for (final scenario in [
    (
      mode: TransferConflictMode.mergeKeepLocal,
      imported: 2,
      replaced: 0,
      skipped: 1,
    ),
    (
      mode: TransferConflictMode.mergeUseImport,
      imported: 2,
      replaced: 1,
      skipped: 0,
    ),
    (
      mode: TransferConflictMode.replaceCategory,
      imported: 2,
      replaced: 1,
      skipped: 0,
    ),
  ]) {
    test(
      'restoreLearning ${scenario.mode.name} reports source counts by ID',
      () async {
        await _seedSingle(library, study);
        final incoming = _backup(
          sources: [
            _pack('local.pack', wordId: 'local.pack.replacement'),
            _pack('new.pack.one', wordId: 'new.pack.one.word'),
            _pack('new.pack.two', wordId: 'new.pack.two.word'),
          ],
          plan: _plan(
            'incoming.plan',
            materialIds: const ['local.pack', 'new.pack.one', 'new.pack.two'],
          ),
          events: const [],
        );

        final summary = await service.restoreLearning(
          backup: incoming,
          mode: scenario.mode,
        );

        expect(summary.importedCount, scenario.imported);
        expect(summary.replacedCount, scenario.replaced);
        expect(summary.skippedCount, scenario.skipped);
        expect(summary.warnings, isEmpty);
      },
    );
  }

  test('restoreLearning reports identical sources as unchanged', () async {
    await _seedSingle(library, study);
    final backup = decodeLearningBackup(await service.buildBackup(now: _now));

    final summary = await service.restoreLearning(
      backup: backup,
      mode: TransferConflictMode.mergeUseImport,
    );

    expect(summary.importedCount, 0);
    expect(summary.replacedCount, 0);
    expect(summary.removedCount, 0);
    expect(summary.skippedCount, 0);
    expect(summary.changed, isFalse);
  });

  test('restoreLearning reports plan-only changes with changed flag', () async {
    await _seedSingle(library, study);
    final backup = decodeLearningBackup(await service.buildBackup(now: _now));
    final incoming = LearningBackup(
      createdAt: backup.createdAt,
      appVersion: backup.appVersion,
      sources: backup.sources,
      canonicalWords: backup.canonicalWords,
      plan: backup.plan!.copyWith(dailyNewCount: 11),
      reviewEvents: backup.reviewEvents,
      attempts: backup.attempts,
      dailyItems: backup.dailyItems,
      questionProgress: backup.questionProgress,
    );

    final summary = await service.restoreLearning(
      backup: incoming,
      mode: TransferConflictMode.mergeUseImport,
    );

    expect(summary.importedCount, 0);
    expect(summary.replacedCount, 0);
    expect(summary.removedCount, 0);
    expect(summary.skippedCount, 0);
    expect(summary.changed, isTrue);
    expect((await library.currentPlan())!.dailyNewCount, 11);
  });

  test('restoreLearning reports dictation-only changes', () async {
    final seeded = await _seedSingle(library, study);
    await _insertDailyItem(
      db,
      seeded.plan,
      seeded.key,
      status: DailyItemStatus.pending,
      stage: LearningWordStage.practice,
      correctCount: 2,
      includeRatedAt: false,
    );
    final backup = decodeLearningBackup(await service.buildBackup(now: _now));
    final original = backup.dailyItems.single;
    final dictationPassedAt = _now.add(const Duration(minutes: 3));
    final incomingItem = DailyItem(
      planId: original.planId,
      localDate: original.localDate,
      canonicalWordKey: original.canonicalWordKey,
      itemType: original.itemType,
      status: original.status,
      ratedAt: original.ratedAt,
      learningStage: original.learningStage,
      learningCorrectCount: original.learningCorrectCount,
      learningWrongStreak: original.learningWrongStreak,
      learningRelearnCount: original.learningRelearnCount,
      learningDictationPassedAt: dictationPassedAt,
      reviewDictationQuestionKey: original.reviewDictationQuestionKey,
      reviewOtherQuestionKey: original.reviewOtherQuestionKey,
      reviewDictationPassedAt: original.reviewDictationPassedAt,
      reviewOtherPassedAt: original.reviewOtherPassedAt,
      reviewWrongCount: original.reviewWrongCount,
      createdAt: original.createdAt,
    );
    final incoming = LearningBackup(
      createdAt: backup.createdAt,
      appVersion: backup.appVersion,
      sources: backup.sources,
      canonicalWords: backup.canonicalWords,
      plan: backup.plan,
      reviewEvents: backup.reviewEvents,
      attempts: backup.attempts,
      dailyItems: [incomingItem],
      questionProgress: backup.questionProgress,
      languages: backup.languages,
      masteredWords: backup.masteredWords,
      reminder: backup.reminder,
    );

    final summary = await service.restoreLearning(
      backup: incoming,
      mode: TransferConflictMode.mergeUseImport,
    );

    expect(summary.changed, isTrue);
    final restored = await db.select(db.dailyItems).getSingle();
    expect(restored.learningDictationPassedAt, isNotNull);
  });

  test(
    'restoreLearning replaceCategory counts removed local-only sources',
    () async {
      await _seedSingle(library, study);
      final incoming = decodeLearningBackup(
        await service.buildBackup(now: _now),
      );
      await library.applyContentImport(
        ContentImportPlan.unchecked(
          LearningContentFile(
            packs: [_pack('local.only', wordId: 'local.only.word')],
          ),
        ),
      );

      final summary = await service.restoreLearning(
        backup: incoming,
        mode: TransferConflictMode.replaceCategory,
      );

      expect(summary.importedCount, 0);
      expect(summary.replacedCount, 0);
      expect(summary.skippedCount, 0);
      expect(summary.removedCount, 1);
      expect(summary.changed, isTrue);
    },
  );

  test(
    'restoreLearning replaceCategory clears learning before restore',
    () async {
      final seeded = await _seedSingle(library, study);
      await _insertAttempt(db, seeded.plan, seeded.key, seeded.questionKey);
      await _insertDailyItem(db, seeded.plan, seeded.key);
      await _insertQuestionProgress(
        db,
        seeded.plan,
        seeded.key,
        seeded.questionKey,
      );
      final replacement = _backup(
        sources: [_pack('backup.only', wordId: 'backup.only.word')],
        plan: _plan('backup.plan', materialIds: const ['backup.only']),
        events: [
          _event(
            'backup.event',
            planId: 'backup.plan',
            wordKey: _backupWordKey,
          ),
        ],
      );

      await service.restoreLearning(
        backup: replacement,
        mode: TransferConflictMode.replaceCategory,
      );

      expect((await library.listPacks()).map((source) => source.id), [
        'backup.only',
      ]);
      expect((await library.currentPlan())!.id, 'backup.plan');
      expect(
        (await db.select(db.reviewEvents).get()).map((event) => event.id),
        ['backup.event'],
      );
      expect(await db.select(db.attempts).get(), isEmpty);
      expect(await db.select(db.dailyItems).get(), isEmpty);
      expect(await db.select(db.questionProgress).get(), isEmpty);
    },
  );

  test('v5 export clears and restores two-phase daily state', () async {
    final seeded = await _seedSingle(library, study);
    final questions = await db.select(db.canonicalQuestions).get();
    final dictationKey = questions.first.key;
    final otherKey = questions.last.key;
    final dictationPassedAt = _t0.add(const Duration(minutes: 6));
    final otherPassedAt = _t0.add(const Duration(minutes: 7));
    await _insertDailyItem(
      db,
      seeded.plan,
      seeded.key,
      itemType: DailyItemType.review,
      status: DailyItemStatus.pending,
      stage: LearningWordStage.practice,
      correctCount: 2,
      wrongStreak: 1,
      relearnCount: 1,
      dictationQuestionKey: dictationKey,
      otherQuestionKey: otherKey,
      dictationPassedAt: dictationPassedAt,
      otherPassedAt: otherPassedAt,
      reviewWrongCount: 3,
    );

    final bytes = await service.exportBackup(now: _now);
    final backup = decodeLearningBackup(utf8.decode(bytes));
    final raw = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
    final rawItem =
        (raw['dailyItems']! as List<Object?>).single! as Map<String, Object?>;
    expect(backup.schemaVersion, 10);
    expect(rawItem['learningStage'], 'practice');
    expect(rawItem['learningCorrectCount'], 2);
    expect(rawItem['learningWrongStreak'], 1);
    expect(rawItem['learningRelearnCount'], 1);
    expect(rawItem['reviewDictationQuestionKey'], dictationKey);
    expect(rawItem['reviewOtherQuestionKey'], otherKey);
    expect(
      rawItem['reviewDictationPassedAt'],
      dictationPassedAt.toIso8601String(),
    );
    expect(rawItem['reviewOtherPassedAt'], otherPassedAt.toIso8601String());
    expect(rawItem['reviewWrongCount'], 3);

    await db.delete(db.dailyItems).go();
    expect(await db.select(db.dailyItems).get(), isEmpty);

    await service.restore(backup: backup, mode: RestoreMode.replaceAll);
    final restored = (await db.select(db.dailyItems).get()).single;
    expect(restored.learningStage, LearningWordStage.practice.wire);
    expect(restored.learningCorrectCount, 2);
    expect(restored.learningWrongStreak, 1);
    expect(restored.learningRelearnCount, 1);
    expect(restored.reviewDictationQuestionKey, dictationKey);
    expect(restored.reviewOtherQuestionKey, otherKey);
    expect(restored.reviewDictationPassedAt?.toUtc(), dictationPassedAt);
    expect(restored.reviewOtherPassedAt?.toUtc(), otherPassedAt);
    expect(restored.reviewWrongCount, 3);
  });

  for (final mode in [RestoreMode.replaceAll, RestoreMode.mergeRecords]) {
    test(
      '${mode.name} preserves pending legacy ratedAt without a new event',
      () async {
        final seeded = await _seedSingle(library, study);
        final pack = _pack('local.pack', wordId: 'local.pack.word');
        final canonical = _canonicalWords([pack]).single;
        final events = await study.reviewEventsForReplay();
        final ratedAt = _t0.add(const Duration(minutes: 5));
        final learningDictationPassedAt = _t0.add(const Duration(minutes: 4));

        await _insertDailyItem(
          db,
          seeded.plan,
          seeded.key,
          status: DailyItemStatus.pending,
          stage: LearningWordStage.practice,
          correctCount: 2,
          learningDictationPassedAt: learningDictationPassedAt,
          includeRatedAt: false,
        );
        final incomingItem = DailyItem(
          planId: seeded.plan.id,
          localDate: '2026-10-22',
          canonicalWordKey: seeded.key,
          itemType: DailyItemType.newItem,
          status: DailyItemStatus.pending,
          ratedAt: ratedAt,
          learningStage: LearningWordStage.practice,
          learningCorrectCount: 2,
          learningDictationPassedAt: learningDictationPassedAt,
          createdAt: _t0,
        );
        final backup = LearningBackup(
          createdAt: _t0,
          appVersion: '1.0.0-test',
          sources: [pack],
          canonicalWords: [canonical],
          plan: seeded.plan,
          reviewEvents: events,
          attempts: const [],
          dailyItems: [incomingItem],
          questionProgress: const [],
        );

        await service.restore(backup: backup, mode: mode);

        final restored = (await db.select(db.dailyItems).get()).single;
        expect(restored.status, DailyItemStatus.pending.wire);
        expect(restored.ratedAt?.toUtc(), ratedAt);
        expect(await db.select(db.reviewEvents).get(), hasLength(1));

        final ordinaryQuestion = canonical.questions.firstWhere(
          (question) => question.type != LearningQuestionType.dictation,
        );
        final result = await study.submitLearningAnswer(
          plan: seeded.plan,
          canonicalWordKey: seeded.key,
          canonicalQuestionKey: ordinaryQuestion.id,
          presentedQuestion: ordinaryQuestion,
          localDate: '2026-10-22',
          answerText: ordinaryQuestion.type == LearningQuestionType.choice
              ? null
              : ordinaryQuestion.answers.first,
          optionIndex: ordinaryQuestion.type == LearningQuestionType.choice
              ? ordinaryQuestion.options.indexOf(ordinaryQuestion.answers.first)
              : null,
          answeredAt: _t0.add(const Duration(minutes: 6)),
        );

        expect(result.correct, isTrue);
        expect(result.item.status, DailyItemStatus.done);
        expect(result.item.ratedAt?.toUtc(), ratedAt);
        expect(await db.select(db.reviewEvents).get(), hasLength(1));
      },
    );
  }

  test(
    'completed two-phase v5 export survives clearing and restore exactly',
    () async {
      final source = _pack('local.pack', wordId: 'local.pack.word');
      final reviewSource = _pack('backup.only', wordId: 'backup.only.word');
      await library.applyContentImport(
        ContentImportPlan.unchecked(
          LearningContentFile(packs: [source, reviewSource]),
        ),
      );
      final plan = await library.savePlan(
        materialIds: [source.id, reviewSource.id],
        languageCode: 'en',
        dailyNewCount: 1,
      );
      final words = await library.matchingWords(plan);
      final reviewWord = words.singleWhere((word) => word.headword == 'backup');
      await db
          .into(db.learningCards)
          .insert(
            LearningCardRow(
              cardId: 1,
              cardKey: cardKeyFor(plan.id, reviewWord.key),
              planId: plan.id,
              canonicalWordKey: reviewWord.key,
              stability: 2,
              difficulty: 5,
              dueDate: _now.subtract(const Duration(hours: 1)),
              lastReview: _now.subtract(const Duration(days: 2)),
              elapsedDays: 2,
              scheduledDays: 2,
              reps: 1,
              lapses: 0,
              state: LearningCardState.review.wire,
              createdAt: _now.subtract(const Duration(days: 3)),
              updatedAt: _now.subtract(const Duration(days: 2)),
            ),
          );

      final controller = LearningSessionController(
        library: library,
        study: study,
        mastered: MasteredWordStore(db),
        clock: FixedLearningClock(_now),
        scheduler: DailyLearningScheduler(),
      );
      await controller.start();
      await controller.remember();
      for (var answer = 0; answer < 4; answer++) {
        await _answerControllerCorrectly(controller);
      }
      expect(controller.state.phase, LearningSessionPhase.transitioning);
      await controller.beginReinforcement();
      for (var answer = 0; answer < 2; answer++) {
        await _answerControllerCorrectly(controller);
      }
      expect(controller.state.phase, LearningSessionPhase.finished);

      final beforeItems = await _dailyItemSnapshots(db);
      final beforeEvents = await _reviewEventSnapshots(db);
      expect(beforeItems, hasLength(2));
      expect(
        beforeItems.every(
          (item) => item['status'] == DailyItemStatus.done.wire,
        ),
        isTrue,
      );
      expect(beforeEvents, hasLength(2));
      final completedReview = beforeItems.singleWhere(
        (item) => item['itemType'] == DailyItemType.review.wire,
      );
      expect(completedReview['reviewDictationQuestionKey'], isNotNull);
      expect(completedReview['reviewOtherQuestionKey'], isNotNull);
      expect(completedReview['reviewDictationPassedAt'], isNotNull);
      expect(completedReview['reviewOtherPassedAt'], isNotNull);

      final bytes = await service.exportBackup(now: _now);
      final backup = decodeLearningBackup(utf8.decode(bytes));
      expect(backup.schemaVersion, 10);
      await _clearLearningTables(db);
      expect(await db.select(db.dailyItems).get(), isEmpty);
      expect(await db.select(db.reviewEvents).get(), isEmpty);

      await service.restore(backup: backup, mode: RestoreMode.replaceAll);

      expect(await _dailyItemSnapshots(db), beforeItems);
      expect(await _reviewEventSnapshots(db), beforeEvents);
    },
  );

  test('restoring a v4 backup applies two-phase defaults', () async {
    final key = _canonicalWords([
      _pack('local.pack', wordId: 'local.pack.word'),
    ]).single.key;
    final plan = _plan('local.plan');
    final dailyItem = DailyItem(
      planId: plan.id,
      localDate: '2026-10-22',
      canonicalWordKey: key,
      itemType: DailyItemType.newItem,
      status: DailyItemStatus.done,
      ratedAt: _t0.add(const Duration(minutes: 2)),
      createdAt: _t0,
    );
    final backup = _singleBackup(schemaVersion: 4, dailyItems: [dailyItem]);

    await service.restore(backup: backup, mode: RestoreMode.replaceAll);

    final restored = (await db.select(db.dailyItems).get()).single;
    expect(restored.learningStage, LearningWordStage.card.wire);
    expect(restored.learningCorrectCount, 0);
    expect(restored.learningWrongStreak, 0);
    expect(restored.learningRelearnCount, 0);
    expect(restored.reviewDictationQuestionKey, isNull);
    expect(restored.reviewOtherQuestionKey, isNull);
    expect(restored.reviewDictationPassedAt, isNull);
    expect(restored.reviewOtherPassedAt, isNull);
    expect(restored.reviewWrongCount, 0);
  });

  test(
    'restoring a v5 pure-domain plan persists derived material IDs',
    () async {
      final json = _legacyV5Json(
        packWordDomains: const {
          'pack.a': ['商务'],
          'pack.b': [' 商务 '],
        },
      );

      await service.restore(
        backup: decodeLearningBackup(jsonEncode(json)),
        mode: RestoreMode.replaceAll,
      );

      final plan = await library.currentPlan();
      expect(plan, isNotNull);
      expect(plan!.materialIds, ['pack.a', 'pack.b']);
      final links = await db.select(db.learningPlanMaterials).get();
      expect(
        links.map((link) => link.packId),
        unorderedEquals(['pack.a', 'pack.b']),
      );
    },
  );

  test('restoring a v5 mixed-domain candidate requires reselection', () async {
    final json = _legacyV5Json(
      packWordDomains: const {
        'pack.a': ['商务'],
        'pack.b': ['商务', '旅行'],
      },
    );

    await service.restore(
      backup: decodeLearningBackup(jsonEncode(json)),
      mode: RestoreMode.replaceAll,
    );

    final plan = await library.currentPlan();
    expect(plan, isNotNull);
    expect(plan!.materialIds, isEmpty);
    expect(await db.select(db.learningPlanMaterials).get(), isEmpty);
  });

  test(
    'restore rejects a dangling material ID instead of binding local data',
    () async {
      final local = _pack('local.pack', wordId: 'local.pack.word');
      await library.applyContentImport(
        ContentImportPlan.unchecked(LearningContentFile(packs: [local])),
      );
      final base = _singleBackup(
        packId: 'backup.source',
        planId: 'backup.plan',
      );
      final invalid = LearningBackup(
        createdAt: base.createdAt,
        appVersion: base.appVersion,
        sources: base.sources,
        canonicalWords: base.canonicalWords,
        plan: base.plan!.copyWith(materialIds: const ['local.pack']),
        reviewEvents: base.reviewEvents,
        attempts: base.attempts,
        dailyItems: base.dailyItems,
        questionProgress: base.questionProgress,
      );

      await expectLater(
        service.restore(backup: invalid, mode: RestoreMode.mergeUseBackup),
        throwsA(isA<LearningFormatException>()),
      );

      expect((await library.listPacks()).single.id, 'local.pack');
      expect(await db.select(db.learningPlanMaterials).get(), isEmpty);
    },
  );

  test('restoring a v3 backup seeds the unified catalog', () async {
    await _seedSingle(library, study);
    final v3Json = _legacyV5Json(
      packWordDomains: const {
        'local.pack': ['商务'],
      },
    )..['schemaVersion'] = 3;
    v3Json.remove('languages');
    v3Json.remove('domains');

    // A second service restores the same database after a full wipe.
    gateway.pickResult = _picked('backup.json', jsonEncode(v3Json));
    final restore = LearningBackupService(
      database: db,
      gateway: gateway,
      studyRepository: study,
      clock: FixedLearningClock(_now),
    );
    await restore.restore(
      backup: decodeLearningBackup(jsonEncode(v3Json)),
      mode: RestoreMode.replaceAll,
    );

    final languages = await LearningLanguageRepository(
      db,
      clock: FixedLearningClock(_now),
    ).listLanguages();
    expect(languages.map((language) => language.code), contains('en'));
    final restoredPlan = await library.currentPlan();
    expect(restoredPlan?.materialIds, ['local.pack']);
  });

  test('pick backup decodes v3 and returns null on cancellation', () async {
    final v3Json = _legacyV5Json(
      packWordDomains: const {
        'local.pack': ['商务'],
      },
    )..['schemaVersion'] = 3;
    v3Json.remove('languages');
    v3Json.remove('domains');
    gateway.pickResult = _picked('backup.json', jsonEncode(v3Json));

    final picked = await service.pickBackup();

    expect(picked, isNotNull);
    expect(picked!.schemaVersion, 3);
    expect(picked.sources.single.id, 'local.pack');
    expect(picked.plan!.materialIds, ['local.pack']);
    expect(gateway.pickJsonCalls, 1);

    gateway.pickResult = null;
    expect(await service.pickBackup(), isNull);
    expect(gateway.pickJsonCalls, 2);
  });

  test('invalid picked bytes throw a learning format error', () async {
    gateway.pickResult = PickedDeviceFile(
      fileName: 'backup.json',
      bytes: Uint8List.fromList([0xff, 0xfe, 0xfd]),
    );

    await expectLater(
      service.pickBackup(),
      throwsA(isA<LearningFormatException>()),
    );
    expect(gateway.pickJsonCalls, 1);
  });

  test(
    'replace all with an empty v3 backup clears the local library',
    () async {
      await _seedSingle(library, study);

      await service.restore(
        backup: _emptyBackup(),
        mode: RestoreMode.replaceAll,
      );

      expect(await library.listPacks(), isEmpty);
      expect(await db.select(db.learningPlans).get(), isEmpty);
      expect(await db.select(db.sourceWords).get(), isEmpty);
      expect(await db.select(db.canonicalWords).get(), isEmpty);
      expect(await db.select(db.canonicalWordSources).get(), isEmpty);
      expect(await db.select(db.canonicalQuestions).get(), isEmpty);
      expect(await db.select(db.reviewEvents).get(), isEmpty);
      expect(await db.select(db.learningCards).get(), isEmpty);
      expect(await library.currentPlan(), isNull);
    },
  );

  test(
    'a no-plan v3 backup restores sources without creating a plan',
    () async {
      final pack = _pack('source.only', wordId: 'source.word');
      final backup = _backup(sources: [pack], plan: null, events: const []);

      await service.restore(backup: backup, mode: RestoreMode.replaceAll);

      expect(await library.currentPlan(), isNull);
      expect((await library.listPacks()).single.id, pack.id);
      expect(await db.select(db.canonicalWords).get(), hasLength(1));
      expect(await db.select(db.learningCards).get(), isEmpty);
    },
  );

  test('version 1 is rejected before any restore write', () async {
    await _seedSingle(library, study);
    final before = await _snapshotIds(db, library);

    await expectLater(
      service.restore(
        backup: _singleBackup(schemaVersion: 1),
        mode: RestoreMode.replaceAll,
      ),
      throwsA(isA<LearningFormatException>()),
    );

    expect(await _snapshotIds(db, library), before);
  });

  test('version 2 is rejected before any restore write', () async {
    await _seedSingle(library, study);
    final before = await _snapshotIds(db, library);

    await expectLater(
      service.restore(
        backup: _singleBackup(schemaVersion: 2),
        mode: RestoreMode.replaceAll,
      ),
      throwsA(isA<LearningFormatException>()),
    );

    expect(await _snapshotIds(db, library), before);
  });

  test(
    'backup restore replays events in canonical chronological order',
    () async {
      final capturing = _CapturingReplayStudyRepository(db);
      final restoring = LearningBackupService(
        database: db,
        gateway: gateway,
        studyRepository: capturing,
        clock: FixedLearningClock(_now),
        appVersion: '1.0.0-test',
      );

      await restoring.restore(
        backup: _singleBackup(),
        mode: RestoreMode.replaceAll,
      );

      expect(capturing.replayOrders, [ReviewReplayOrder.chronological]);
    },
  );

  test(
    'restore rebuilds every matching card after a source was deleted',
    () async {
      final first = _pack('source.one', wordId: 'source.one.word');
      final second = _pack('source.two', wordId: 'source.two.word');
      await library.applyContentImport(
        ContentImportPlan.unchecked(
          LearningContentFile(packs: [first, second]),
        ),
      );
      final plan = await library.savePlan(
        materialIds: [first.id, second.id],
        languageCode: 'en',
        dailyNewCount: 7,
      );
      final canonical = (await library.matchingWords(plan)).single;
      final question = canonical.questions.first;
      await study.rate(
        plan: plan,
        canonicalWordKey: canonical.key,
        rating: LearningRating.good,
        reviewedAt: _t0,
      );
      await _insertQuestionProgress(db, plan, canonical.key, question.id);
      final bytes = await service.exportBackup(now: _now);
      final backup = decodeLearningBackup(utf8.decode(bytes));

      await library.deleteSource(second.id);
      expect((await library.loadPack(second.id)), isNull);

      await service.restore(backup: backup, mode: RestoreMode.replaceAll);

      expect((await library.listPacks()).map((source) => source.id).toSet(), {
        first.id,
        second.id,
      });
      expect(await db.select(db.canonicalWords).get(), hasLength(1));
      expect(await db.select(db.canonicalWordSources).get(), hasLength(2));
      expect(await db.select(db.learningCards).get(), hasLength(1));
      expect(
        (await db.select(db.reviewEvents).get()).single.canonicalWordKey,
        canonical.key,
      );
      expect(
        (await db.select(db.questionProgress).get())
            .single
            .canonicalQuestionKey,
        question.id,
      );
      final overview = await LearningStatsRepository(
        db,
        clock: FixedLearningClock(_now),
      ).overviewForPlan((await library.currentPlan())!);
      expect(overview.learnedCount, 1);
    },
  );

  test(
    'merge keep local keeps the local plan and adds backup-only sources',
    () async {
      await _seedSingle(library, study);
      final backup = _backup(
        sources: [_pack('backup.only', wordId: 'backup.word')],
        plan: _plan('backup.plan', materialIds: const ['backup.only']),
        events: [
          _event(
            'backup.event',
            planId: 'backup.plan',
            wordKey: _backupWordKey,
          ),
        ],
      );

      await service.restore(backup: backup, mode: RestoreMode.mergeKeepLocal);

      final plan = (await library.currentPlan())!;
      expect(plan.materialIds, ['local.pack']);
      expect((await library.listPacks()).map((source) => source.id).toSet(), {
        'local.pack',
        'backup.only',
      });
      expect(
        (await db.select(db.reviewEvents).get())
            .map((event) => event.id)
            .toSet(),
        containsAll(<String>['backup.event']),
      );
      expect(await db.select(db.learningCards).get(), hasLength(2));
    },
  );

  test('merge use backup keeps local-only sources as extra content', () async {
    await _seedSingle(library, study);
    final backup = _backup(
      sources: [_pack('backup.only', wordId: 'backup.word')],
      plan: _plan('backup.plan', materialIds: const ['backup.only']),
      events: const [],
    );

    await service.restore(backup: backup, mode: RestoreMode.mergeUseBackup);

    final plan = (await library.currentPlan())!;
    expect(plan.id, 'backup.plan');
    expect(plan.materialIds, ['backup.only']);
    expect((await library.listPacks()).map((source) => source.id).toSet(), {
      'local.pack',
      'backup.only',
    });
    expect(await db.select(db.learningCards).get(), hasLength(2));
  });

  test('content-only replace keeps the local plan and daily state', () async {
    final seeded = await _seedSingle(library, study);
    final backup = _backup(
      sources: [_pack('backup.only', wordId: 'backup.word')],
      plan: null,
      events: const [],
    );

    await service.restore(backup: backup, mode: RestoreMode.replaceAll);

    final plan = (await library.currentPlan())!;
    expect(plan.id, seeded.plan.id);
    expect(plan.languageCode, 'en');
    expect(plan.dailyNewCount, 7);
    final events = await db.select(db.reviewEvents).get();
    expect(events, isNotEmpty);
    expect(events.every((event) => event.planId == seeded.plan.id), isTrue);
    expect(
      (await db.select(db.learningCards).get())
          .where((row) => row.planId == seeded.plan.id)
          .length,
      greaterThanOrEqualTo(1),
    );
  });
  test('merge records replays the union of remapped review events', () async {
    final seeded = await _seedSingle(library, study);
    final backup = _backup(
      sources: [_pack('backup.only', wordId: 'backup.word')],
      plan: _plan('backup.plan', materialIds: const ['backup.only']),
      events: [
        _event(
          'backup.event',
          planId: 'backup.plan',
          wordKey: _backupWordKey,
          reviewedAt: _t0.add(const Duration(hours: 1)),
        ),
      ],
    );

    await service.restore(backup: backup, mode: RestoreMode.mergeRecords);

    expect((await library.currentPlan())!.id, seeded.plan.id);
    expect(
      (await db.select(db.reviewEvents).get()).map((event) => event.id).toSet(),
      hasLength(2),
    );
    expect(
      (await db.select(db.reviewEvents).get()).every(
        (event) => event.planId == seeded.plan.id,
      ),
      isTrue,
    );
    expect(await db.select(db.learningCards).get(), hasLength(2));
  });

  test('merge records persists one coherent two-phase daily state', () async {
    final seeded = await _seedSingle(library, study);
    final questions = await db.select(db.canonicalQuestions).get();
    final localPassedAt = _t0.add(const Duration(hours: 2));
    final incomingPassedAt = _t0.add(const Duration(hours: 1));
    await _insertDailyItem(
      db,
      seeded.plan,
      seeded.key,
      itemType: DailyItemType.review,
      status: DailyItemStatus.pending,
      dictationQuestionKey: questions[0].key,
      dictationPassedAt: localPassedAt,
    );
    final incoming = DailyItem(
      planId: seeded.plan.id,
      localDate: '2026-10-22',
      canonicalWordKey: seeded.key,
      itemType: DailyItemType.review,
      status: DailyItemStatus.pending,
      reviewDictationQuestionKey: questions[1].key,
      reviewOtherQuestionKey: questions[2].key,
      reviewDictationPassedAt: incomingPassedAt,
      createdAt: _t0,
    );

    await service.restore(
      backup: _singleBackup(planId: seeded.plan.id, dailyItems: [incoming]),
      mode: RestoreMode.mergeRecords,
    );

    final restored = (await db.select(db.dailyItems).get()).single;
    expect(restored.reviewDictationQuestionKey, questions[1].key);
    expect(restored.reviewOtherQuestionKey, questions[2].key);
    expect(restored.reviewDictationPassedAt?.toUtc(), incomingPassedAt);
  });

  test(
    'restore keeps stats across every word in the selected material',
    () async {
      final pack = const LearningPack(
        id: 'scope.pack',
        version: 1,
        title: 'Scope source',
        language: LearningLanguage(code: 'en', name: 'English'),
        words: [
          LearningWord(
            id: 'scope.match',
            headword: 'study',
            senseKey: 'learning',
            forms: [LearningForm(key: 'base', text: 'study')],
            definitions: ['学习'],
            questions: [
              LearningQuestion(
                id: 'scope.match.general',
                type: LearningQuestionType.dictation,
                stem: 'Spell the word study.',
                answers: ['study'],
              ),
              LearningQuestion(
                id: 'scope.match.base',
                type: LearningQuestionType.fillBlank,
                stem: 'Write the base form: ___',
                formKey: 'base',
                answers: ['study'],
              ),
              LearningQuestion(
                id: 'scope.match.base.two',
                type: LearningQuestionType.dictation,
                stem: 'Spell the base form: ___',
                formKey: 'base',
                answers: ['study'],
              ),
            ],
          ),
          LearningWord(
            id: 'scope.hidden',
            headword: 'travel',
            senseKey: 'journey',
            forms: [LearningForm(key: 'base', text: 'travel')],
            definitions: ['旅行'],
            questions: [
              LearningQuestion(
                id: 'scope.hidden.general',
                type: LearningQuestionType.dictation,
                stem: 'Spell the word travel.',
                answers: ['travel'],
              ),
              LearningQuestion(
                id: 'scope.hidden.base',
                type: LearningQuestionType.fillBlank,
                stem: 'Write the base form: ___',
                formKey: 'base',
                answers: ['travel'],
              ),
              LearningQuestion(
                id: 'scope.hidden.base.two',
                type: LearningQuestionType.dictation,
                stem: 'Spell the base form: ___',
                formKey: 'base',
                answers: ['travel'],
              ),
            ],
          ),
        ],
      );
      await library.applyContentImport(
        ContentImportPlan.unchecked(LearningContentFile(packs: [pack])),
      );
      final plan = await library.savePlan(
        materialIds: [pack.id],
        languageCode: 'en',
        dailyNewCount: 5,
      );
      final canonical = _canonicalWords([pack]);
      final matching = canonical.firstWhere((word) => word.headword == 'study');
      final hidden = canonical.firstWhere((word) => word.headword == 'travel');
      await study.rate(
        plan: plan,
        canonicalWordKey: matching.key,
        rating: LearningRating.good,
        reviewedAt: _t0,
      );
      await study.rate(
        plan: plan,
        canonicalWordKey: hidden.key,
        rating: LearningRating.good,
        reviewedAt: _t0.add(const Duration(minutes: 1)),
      );
      final bytes = await service.exportBackup(now: _now);

      await service.restore(
        backup: decodeLearningBackup(utf8.decode(bytes)),
        mode: RestoreMode.replaceAll,
      );

      expect(await db.select(db.learningCards).get(), hasLength(2));
      final overview = await LearningStatsRepository(
        db,
        clock: FixedLearningClock(_now),
      ).overviewForPlan((await library.currentPlan())!);
      expect(overview.totalCount, 2);
      expect(overview.learnedCount, 2);
    },
  );

  test('restore preserves planner source order through catalog rebuild and reexport', () async {
    final localShared = _orderedPack(
      'shared.pack',
      title: 'Local shared',
      reading: 'local-reading',
      definitions: const ['local-definition'],
    );
    final localOnly = _orderedPack(
      'local.only',
      title: 'Local only',
      reading: 'local-only-reading',
      definitions: const ['local-only-definition'],
    );
    await library.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(packs: [localShared, localOnly]),
      ),
    );
    await (db.update(db.learningPacks)
          ..where((row) => row.id.equals('shared.pack')))
        .write(LearningPacksCompanion(createdAt: Value(_t0)));
    await (db.update(
      db.learningPacks,
    )..where((row) => row.id.equals('local.only'))).write(
      LearningPacksCompanion(
        createdAt: Value(_t0.subtract(const Duration(hours: 1))),
      ),
    );
    await library.savePlan(
      materialIds: const ['shared.pack', 'local.only'],
      languageCode: 'en',
      dailyNewCount: 5,
    );
    final backupShared = _orderedPack(
      'shared.pack',
      title: 'Backup shared',
      reading: 'backup-reading',
      definitions: const ['backup-definition'],
    );
    final backupLocalOnly = _orderedPack(
      'local.only',
      title: 'Backup local only',
      reading: 'local-only-reading',
      definitions: const ['local-only-definition'],
    );
    final backup = _backup(
      sources: [backupShared, backupLocalOnly],
      plan: _plan(
        'backup.plan',
        materialIds: const ['shared.pack', 'local.only'],
      ),
      events: const [],
    );

    await service.restore(backup: backup, mode: RestoreMode.mergeUseBackup);

    final restoredPlan = (await library.currentPlan())!;
    final restoredWord = (await library.matchingWords(restoredPlan)).single;
    expect(restoredWord.reading, 'backup-reading');
    expect(restoredWord.definitions, [
      'backup-definition',
      'local-only-definition',
    ]);
    var sourceIds = (await library.listPacks())
        .map((source) => source.id)
        .toList();
    expect(
      sourceIds.indexOf('shared.pack'),
      lessThan(sourceIds.indexOf('local.only')),
    );

    await library.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(
          packs: [
            _orderedPack(
              'trigger.pack',
              headword: 'trigger',
              definitions: const ['trigger-definition'],
            ),
          ],
        ),
      ),
    );

    final rebuiltWord = (await library.matchingWords(restoredPlan))
        .firstWhere((word) => word.key == restoredWord.key);
    expect(rebuiltWord.reading, 'backup-reading');
    expect(rebuiltWord.definitions, restoredWord.definitions);
    sourceIds = (await library.listPacks()).map((source) => source.id).toList();
    expect(
      sourceIds.indexOf('shared.pack'),
      lessThan(sourceIds.indexOf('local.only')),
    );

    final exported = decodeLearningBackup(
      utf8.decode(await service.exportBackup(now: _now)),
    );
    final exportedWord = exported.canonicalWords.firstWhere(
      (word) => word.key == restoredWord.key,
    );
    expect(exportedWord.reading, 'backup-reading');
    expect(exportedWord.definitions, restoredWord.definitions);
  });

  test(
    'a replay failure rolls back every restore write in the transaction',
    () async {
      await _seedSingle(library, study);
      final before = await _snapshotIds(db, library);
      final failing = LearningBackupService(
        database: db,
        gateway: gateway,
        studyRepository: _FailingReplayStudyRepository(db),
        clock: FixedLearningClock(_now),
        appVersion: '1.0.0-test',
      );

      await expectLater(
        failing.restore(
          backup: _singleBackup(packId: 'remote.pack', planId: 'remote.plan'),
          mode: RestoreMode.replaceAll,
        ),
        throwsA(isA<StateError>()),
      );

      expect(await _snapshotIds(db, library), before);
    },
  );
}

const _backupWordKey = '["en","商务","backup","learning"]';

Future<void> _answerControllerCorrectly(
  LearningSessionController controller,
) async {
  final question = controller.state.question!;
  if (question.type == LearningQuestionType.choice) {
    final correctIndex = question.options.indexWhere(
      (option) => question.answers.any(
        (answer) => answer.trim().toLowerCase() == option.trim().toLowerCase(),
      ),
    );
    expect(correctIndex, isNot(-1));
    await controller.answer(optionIndex: correctIndex);
  } else {
    await controller.answer(text: question.answers.first);
  }
  expect(controller.state.wrongAnswer, isFalse);
}

Future<List<Map<String, Object?>>> _dailyItemSnapshots(AppDatabase db) async {
  final rows = await db.select(db.dailyItems).get();
  rows.sort(
    (left, right) => left.canonicalWordKey.compareTo(right.canonicalWordKey),
  );
  return [
    for (final row in rows)
      {
        'planId': row.planId,
        'localDate': row.localDate,
        'canonicalWordKey': row.canonicalWordKey,
        'itemType': row.itemType,
        'status': row.status,
        'ratedAt': row.ratedAt,
        'learningStage': row.learningStage,
        'learningCorrectCount': row.learningCorrectCount,
        'learningWrongStreak': row.learningWrongStreak,
        'learningRelearnCount': row.learningRelearnCount,
        'reviewDictationQuestionKey': row.reviewDictationQuestionKey,
        'reviewOtherQuestionKey': row.reviewOtherQuestionKey,
        'reviewDictationPassedAt': row.reviewDictationPassedAt,
        'reviewOtherPassedAt': row.reviewOtherPassedAt,
        'reviewWrongCount': row.reviewWrongCount,
        'createdAt': row.createdAt,
      },
  ];
}

Future<List<Map<String, Object?>>> _reviewEventSnapshots(AppDatabase db) async {
  final rows = await db.select(db.reviewEvents).get();
  rows.sort((left, right) => left.id.compareTo(right.id));
  return [
    for (final row in rows)
      {
        'id': row.id,
        'planId': row.planId,
        'canonicalWordKey': row.canonicalWordKey,
        'rating': row.rating,
        'reviewedAt': row.reviewedAt,
        'algorithmVersion': row.algorithmVersion,
        'elapsedDays': row.elapsedDays,
        'scheduledDays': row.scheduledDays,
        'stability': row.stability,
        'difficulty': row.difficulty,
        'cardPhase': row.cardPhase,
        'learningStepIndex': row.learningStepIndex,
        'reps': row.reps,
        'lapses': row.lapses,
        'totalReviews': row.totalReviews,
      },
  ];
}

Future<void> _clearLearningTables(AppDatabase db) async {
  await db.transaction(() async {
    await db.delete(db.attempts).go();
    await db.delete(db.questionProgress).go();
    await db.delete(db.dailyItems).go();
    await db.delete(db.reviewEvents).go();
    await db.delete(db.learningCards).go();
    await db.delete(db.learningPlans).go();
    await db.delete(db.canonicalWordSources).go();
    await db.delete(db.canonicalQuestions).go();
    await db.delete(db.canonicalWords).go();
    await db.delete(db.sourceWords).go();
    await db.delete(db.learningPacks).go();
  });
}

Future<({LearningPlan plan, String key, String questionKey})> _seedSingle(
  LearningLibraryRepository library,
  StudyRepository study,
) async {
  final pack = _pack('local.pack', wordId: 'local.pack.word');
  await library.applyContentImport(
    ContentImportPlan.unchecked(LearningContentFile(packs: [pack])),
  );
  final plan = await library.savePlan(
    materialIds: [pack.id],
    languageCode: 'en',
    dailyNewCount: 7,
  );
  final canonical = (await library.matchingWords(plan)).single;
  final questionKey = canonical.questions.first.id;
  await study.rate(
    plan: plan,
    canonicalWordKey: canonical.key,
    rating: LearningRating.good,
    reviewedAt: _t0,
  );
  return (plan: plan, key: canonical.key, questionKey: questionKey);
}

Map<String, Object?> _legacyV5Json({
  required Map<String, List<String>> packWordDomains,
}) {
  final sources = [
    for (final entry in packWordDomains.entries)
      _packWithDomains(entry.key, entry.value),
  ];
  final plan = LearningPlan(
    id: 'legacy.plan',
    languageCode: 'en',
    materialIds: [for (final source in sources) source.id],
    dailyNewCount: 7,
    createdAt: _t0,
    updatedAt: _t0,
  );
  final backup = LearningBackup(
    createdAt: _t0,
    appVersion: '1.0.0-test',
    sources: sources,
    canonicalWords: _canonicalWords(sources),
    plan: plan,
    reviewEvents: const [],
    attempts: const [],
    dailyItems: const [],
    questionProgress: const [],
  );
  final json = jsonDecode(encodeLearningBackup(backup)) as Map<String, Object?>;
  json['schemaVersion'] = 5;
  json.remove('reminder');
  json.remove('masteredWords');
  for (final rawSource in json['sources']! as List<Object?>) {
    (rawSource! as Map<String, Object?>).remove('contentHash');
  }
  final rawPlan = json['plan']! as Map<String, Object?>;
  rawPlan.remove('materialIds');
  rawPlan['domain'] = '商务';
  final keyMap = <String, String>{};
  final rawCanonicalWords = json['canonicalWords']! as List<Object?>;
  for (final rawWord in rawCanonicalWords) {
    final word = rawWord! as Map<String, Object?>;
    word['domain'] = '商务';
    final newKey = word['key']! as String;
    final oldKey = jsonEncode([
      normalizeLanguageCode(word['languageCode']! as String),
      normalizeIdentityText(word['domain']! as String),
      normalizeIdentityText(word['headword']! as String),
      normalizeIdentityText(word['senseKey']! as String),
    ]);
    keyMap[newKey] = oldKey;
    word['key'] = oldKey;
  }
  for (final field in const [
    'reviewEvents',
    'attempts',
    'dailyItems',
    'questionProgress',
  ]) {
    for (final rawRecord in json[field]! as List<Object?>) {
      final record = rawRecord! as Map<String, Object?>;
      final key = record['canonicalWordKey'];
      if (key is String && keyMap.containsKey(key)) {
        record['canonicalWordKey'] = keyMap[key]!;
      }
    }
  }
  final rawSources = json['sources']! as List<Object?>;
  for (var index = 0; index < rawSources.length; index++) {
    final rawSource = rawSources[index]! as Map<String, Object?>;
    final words = rawSource['words']! as List<Object?>;
    final domains = packWordDomains.values.elementAt(index);
    for (var wordIndex = 0; wordIndex < words.length; wordIndex++) {
      (words[wordIndex]! as Map<String, Object?>)['domain'] =
          domains[wordIndex % domains.length];
    }
  }
  return json;
}

LearningPack _packWithDomains(String id, List<String> wordDomains) {
  if (wordDomains.isEmpty) {
    throw ArgumentError.value(wordDomains, 'wordDomains', 'Must not be empty.');
  }
  final words = <LearningWord>[
    for (var index = 0; index < wordDomains.length; index++)
      LearningWord(
        id: '$id.word.$index',
        headword: index == 0 ? 'study' : 'travel',
        senseKey: 'learning',
        forms: [
          LearningForm(key: 'base', text: index == 0 ? 'study' : 'travel'),
        ],
        definitions: const ['学习'],
        questions: _wordQuestions(
          '$id.word.$index',
          index == 0 ? 'study' : 'travel',
        ),
      ),
  ];
  return _hashPack(
    LearningPack(
      id: id,
      version: 1,
      title: 'Source $id',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: words,
    ),
  );
}

LearningBackup _emptyBackup() =>
    _backup(sources: const [], plan: null, events: const []);

LearningBackup _singleBackup({
  String packId = 'local.pack',
  String planId = 'local.plan',
  int schemaVersion = 5,
  List<DailyItem> dailyItems = const [],
}) {
  final pack = _pack(packId, wordId: '$packId.word');
  final plan = _plan(planId, materialIds: [packId]);
  final canonical = _canonicalWords([pack]).single;
  return LearningBackup(
    schemaVersion: schemaVersion,
    createdAt: _t0,
    appVersion: '1.0.0-test',
    sources: [pack],
    canonicalWords: [canonical],
    plan: plan,
    reviewEvents: [
      _event('backup.event', planId: plan.id, wordKey: canonical.key),
    ],
    attempts: const [],
    dailyItems: dailyItems,
    questionProgress: const [],
  );
}

LearningBackup _backup({
  required List<LearningPack> sources,
  required LearningPlan? plan,
  required List<ReviewEvent> events,
  LearningReminderConfig reminder = LearningReminderConfig.defaults,
}) {
  return LearningBackup(
    createdAt: _t0,
    appVersion: '1.0.0-test',
    sources: sources,
    canonicalWords: _canonicalWords(sources),
    plan: plan,
    reviewEvents: events,
    attempts: const [],
    dailyItems: const [],
    questionProgress: const [],
    reminder: reminder,
  );
}

LearningPack _orderedPack(
  String id, {
  String headword = 'study',
  String? reading,
  List<String> definitions = const ['学习'],
  String? title,
}) {
  return _hashPack(
    LearningPack(
      id: id,
      version: 1,
      title: title ?? 'Source $id',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: [
        LearningWord(
          id: '$id.word',
          headword: headword,
          reading: reading,
          senseKey: 'learning',
          forms: [LearningForm(key: 'base', text: headword)],
          definitions: definitions,
          questions: _wordQuestions('$id.word', headword),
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

LearningWord _emptyQuestionWord(
  String id,
  String headword,
  String definition, {
  String senseKey = 'learning',
}) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: senseKey,
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: [definition],
    questions: const [],
  );
}

LearningPack _pack(
  String id, {
  required String wordId,
  String? title,
  LearningLanguage language = const LearningLanguage(
    code: 'en',
    name: 'English',
  ),
}) {
  final headword = id == 'backup.only' ? 'backup' : 'study';
  return _hashPack(
    LearningPack(
      id: id,
      version: 1,
      title: title ?? 'Source $id',
      language: language,
      words: [
        LearningWord(
          id: wordId,
          headword: headword,
          senseKey: 'learning',
          forms: [LearningForm(key: 'base', text: headword)],
          definitions: const ['学习'],
          questions: _wordQuestions(wordId, headword),
        ),
      ],
    ),
  );
}

/// One playable general question plus two distinct playable form questions,
/// the smallest set the v3 content codec accepts for a word with one form.
List<LearningQuestion> _wordQuestions(String wordId, String headword) {
  return [
    LearningQuestion(
      id: '$wordId.general',
      type: LearningQuestionType.dictation,
      stem: 'Spell the word $headword.',
      answers: [headword],
    ),
    LearningQuestion(
      id: '$wordId.base',
      type: LearningQuestionType.fillBlank,
      stem: 'Write the base form: ___',
      formKey: 'base',
      answers: [headword],
    ),
    LearningQuestion(
      id: '$wordId.base.two',
      type: LearningQuestionType.dictation,
      stem: 'Spell the base form: ___',
      formKey: 'base',
      answers: [headword],
    ),
  ];
}

LearningPlan _plan(String id, {List<String> materialIds = const []}) =>
    LearningPlan(
      id: id,
      languageCode: 'en',
      materialIds: materialIds,
      dailyNewCount: 7,
      createdAt: _t0,
      updatedAt: _t0,
    );

List<CanonicalWord> _canonicalWords(List<LearningPack> sources) {
  return buildCanonicalWords([
    for (final pack in sources)
      for (final word in pack.words)
        SourceWord(
          packId: pack.id,
          languageCode: pack.language.code,
          word: word,
        ),
  ]);
}

ReviewEvent _event(
  String id, {
  required String planId,
  required String wordKey,
  DateTime? reviewedAt,
}) => ReviewEvent(
  id: id,
  planId: planId,
  canonicalWordKey: wordKey,
  rating: LearningRating.good,
  reviewedAt: reviewedAt ?? _t0,
  algorithmVersion: 'fsrs-2.0.1',
  elapsedDays: 0,
  scheduledDays: 1,
  stability: 1.2,
  difficulty: 5.1,
  cardPhase: LearningCardState.learning,
  learningStepIndex: 1,
  reps: 1,
  lapses: 0,
  totalReviews: 1,
);

Future<void> _insertAttempt(
  AppDatabase db,
  LearningPlan plan,
  String wordKey,
  String questionKey,
) async {
  await db
      .into(db.attempts)
      .insert(
        AttemptRow(
          id: 'attempt.local',
          planId: plan.id,
          canonicalWordKey: wordKey,
          canonicalQuestionKey: questionKey,
          answeredAt: _t0.add(const Duration(minutes: 1)),
          answerJson: jsonEncode({'text': '学习'}),
          correct: true,
        ),
      );
}

Future<void> _insertDailyItem(
  AppDatabase db,
  LearningPlan plan,
  String wordKey, {
  DailyItemType itemType = DailyItemType.newItem,
  DailyItemStatus status = DailyItemStatus.done,
  LearningWordStage stage = LearningWordStage.card,
  int correctCount = 0,
  int wrongStreak = 0,
  int relearnCount = 0,
  DateTime? learningDictationPassedAt,
  String? dictationQuestionKey,
  String? otherQuestionKey,
  DateTime? dictationPassedAt,
  DateTime? otherPassedAt,
  int reviewWrongCount = 0,
  bool includeRatedAt = true,
}) async {
  await db
      .into(db.dailyItems)
      .insert(
        DailyItemRow(
          planId: plan.id,
          localDate: '2026-10-22',
          canonicalWordKey: wordKey,
          itemType: itemType.wire,
          status: status.wire,
          ratedAt: includeRatedAt ? _t0.add(const Duration(minutes: 2)) : null,
          learningStage: stage.wire,
          learningCorrectCount: correctCount,
          learningWrongStreak: wrongStreak,
          learningRelearnCount: relearnCount,
          learningDictationPassedAt: learningDictationPassedAt,
          reviewDictationQuestionKey: dictationQuestionKey,
          reviewOtherQuestionKey: otherQuestionKey,
          reviewDictationPassedAt: dictationPassedAt,
          reviewOtherPassedAt: otherPassedAt,
          reviewWrongCount: reviewWrongCount,
          createdAt: _t0,
        ),
      );
}

Future<void> _insertQuestionProgress(
  AppDatabase db,
  LearningPlan plan,
  String wordKey,
  String questionKey,
) async {
  await db
      .into(db.questionProgress)
      .insert(
        QuestionProgressRow(
          planId: plan.id,
          localDate: '2026-10-22',
          canonicalWordKey: wordKey,
          canonicalQuestionKey: questionKey,
          passedAt: _t0.add(const Duration(minutes: 1)),
        ),
      );
}

Future<Map<String, Object?>> _snapshotIds(
  AppDatabase db,
  LearningLibraryRepository library,
) async {
  return {
    'packs': (await library.listPacks()).map((pack) => pack.id).toList(),
    'plans': (await db.select(db.learningPlans).get())
        .map((plan) => plan.id)
        .toList(),
    'sources': (await db.select(db.sourceWords).get())
        .map((word) => '${word.packId}:${word.id}')
        .toList(),
    'canonicalWords': (await db.select(db.canonicalWords).get())
        .map((word) => word.key)
        .toList(),
    'events': (await db.select(db.reviewEvents).get())
        .map((event) => event.id)
        .toList(),
    'attempts': (await db.select(db.attempts).get())
        .map((attempt) => attempt.id)
        .toList(),
    'dailyItems': (await db.select(db.dailyItems).get())
        .map(
          (item) => '${item.planId}:${item.localDate}:${item.canonicalWordKey}',
        )
        .toList(),
    'progress': (await db.select(db.questionProgress).get())
        .map(
          (progress) =>
              '${progress.planId}:${progress.localDate}:'
              '${progress.canonicalWordKey}:${progress.canonicalQuestionKey}',
        )
        .toList(),
    'cards': (await db.select(db.learningCards).get())
        .map((card) => card.cardKey)
        .toList(),
  };
}

PickedDeviceFile _picked(String name, String source) {
  return PickedDeviceFile(
    fileName: name,
    bytes: Uint8List.fromList(utf8.encode(source)),
  );
}

final class _FailingReplayStudyRepository extends StudyRepository {
  _FailingReplayStudyRepository(super.database);

  @override
  Future<void> rebuildCardsFromEvents({
    DateTime? ensureAllCardsAt,
    ReviewReplayOrder order = ReviewReplayOrder.cardSequence,
  }) async {
    throw StateError('injected replay failure');
  }
}

final class _CapturingReplayStudyRepository extends StudyRepository {
  _CapturingReplayStudyRepository(super.database);

  final List<ReviewReplayOrder> replayOrders = [];

  @override
  Future<void> rebuildCardsFromEvents({
    DateTime? ensureAllCardsAt,
    ReviewReplayOrder order = ReviewReplayOrder.cardSequence,
  }) {
    replayOrders.add(order);
    return super.rebuildCardsFromEvents(
      ensureAllCardsAt: ensureAllCardsAt,
      order: order,
    );
  }
}

final class _FakeDeviceFileGateway implements DeviceFileGateway {
  PickedDeviceFile? pickResult;
  Object? shareError;
  int pickJsonCalls = 0;
  int pickAudioCalls = 0;
  int shareCalls = 0;
  String? sharedName;
  Uint8List? sharedBytes;

  @override
  Future<PickedDeviceFile?> pickAudioFile() async {
    pickAudioCalls++;
    return null;
  }

  @override
  Future<PickedDeviceFile?> pickJsonFile() async {
    pickJsonCalls++;
    return pickResult;
  }

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    shareCalls++;
    sharedName = fileName;
    sharedBytes = bytes;
    final error = shareError;
    if (error != null) {
      throw error;
    }
  }
}
