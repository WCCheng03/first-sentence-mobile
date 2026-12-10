import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_snapshot_repairer.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_settings_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_voice_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:sqlite3/sqlite3.dart';

final DateTime _now = DateTime.utc(2026, 11, 5, 10);

final class _CapturingGateway implements SnapshotFileGateway {
  Uint8List? sharedBytes;

  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    sharedBytes = bytes;
  }
}

AppDatabase _openFile(File file) {
  return AppDatabase.forTesting(NativeDatabase(file));
}

Future<void> _seedLanguage(AppDatabase db, String code, String name) async {
  await db
      .into(db.learningLanguages)
      .insert(
        LearningLanguagesCompanion.insert(
          code: code,
          name: name,
          nativeName: Value(name),
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<void> _resetLiveFile() async {
  final liveFile = await resolveDatabaseFile();
  for (final path in [liveFile.path, '-wal', '-shm']) {
    final file = File(path);
    if (file.existsSync()) {
      file.deleteSync();
    }
  }
}

Future<Uint8List> _mutateSnapshot(
  Uint8List bytes,
  void Function(Database snapshot) mutate,
) async {
  final tempDir = await Directory.systemTemp.createTemp('partial-mutate-');
  try {
    final file = File('${tempDir.path}/snapshot.sqlite')
      ..writeAsBytesSync(bytes);
    final snapshot = sqlite3.open(file.path);
    try {
      mutate(snapshot);
    } finally {
      snapshot.close();
    }
    return file.readAsBytesSync();
  } finally {
    await tempDir.delete(recursive: true);
  }
}

Future<void> _seedSentencePracticeGraph(AppDatabase db) async {
  await db
      .into(db.sentencePracticeSessions)
      .insert(
        SentencePracticeSessionsCompanion.insert(
          id: 'practice-session',
          languageCode: 'en',
          languageName: 'English',
          exerciseMode: 'sentence',
          difficulty: 'B1',
          topic: const Value('旅行'),
          contentSource: 'learningPlan',
          sourcePlanId: const Value('plan.en'),
          questionCount: 2,
          status: const Value('completed'),
          createdAt: _now,
          updatedAt: _now,
          completedAt: Value(_now),
        ),
      );
  await db.batch((batch) {
    batch.insertAll(db.sentencePracticeItems, [
      SentencePracticeItemsCompanion.insert(
        id: 'practice-item-1',
        sessionId: 'practice-session',
        sortIndex: 0,
        exerciseType: 'translate',
        promptJson: '{"prompt":"第一题"}',
        status: const Value('completed'),
        createdAt: _now,
        completedAt: Value(_now),
      ),
      SentencePracticeItemsCompanion.insert(
        id: 'practice-item-2',
        sessionId: 'practice-session',
        sortIndex: 1,
        exerciseType: 'complete',
        promptJson: '{"prompt":"第二题"}',
        status: const Value('completed'),
        createdAt: _now,
        completedAt: Value(_now),
      ),
    ]);
    batch.insertAll(db.sentencePracticeAttempts, [
      SentencePracticeAttemptsCompanion.insert(
        id: 'practice-attempt-1',
        itemId: 'practice-item-1',
        attemptNumber: 1,
        answerText: 'I would rather stay home.',
        status: const Value('graded'),
        feedbackJson: const Value('{"grammar":"ok"}'),
        createdAt: _now,
        gradedAt: Value(_now),
      ),
      SentencePracticeAttemptsCompanion.insert(
        id: 'practice-attempt-2',
        itemId: 'practice-item-1',
        attemptNumber: 2,
        answerText: 'I would rather stay at home.',
        status: const Value('graded'),
        feedbackJson: const Value('{"grammar":"better"}'),
        createdAt: _now,
        gradedAt: Value(_now),
      ),
      SentencePracticeAttemptsCompanion.insert(
        id: 'practice-attempt-3',
        itemId: 'practice-item-2',
        attemptNumber: 1,
        answerText: 'Travel broadens the mind.',
        status: const Value('graded'),
        feedbackJson: const Value('{"grammar":"ok"}'),
        createdAt: _now,
        gradedAt: Value(_now),
      ),
    ]);
  });
}

Future<Uint8List> _v24LearningMaterialsSnapshotBytes(
  AppDatabase db,
  _CapturingGateway gateway,
) async {
  await DatabaseSnapshotService(
    database: db,
    gateway: gateway,
  ).exportPartialSnapshot({SnapshotSection.learningMaterials});
  return _mutateSnapshot(gateway.sharedBytes!, (snapshot) {
    snapshot.execute('DROP TABLE sentence_practice_attempts');
    snapshot.execute('DROP TABLE sentence_practice_items');
    snapshot.execute('DROP TABLE sentence_practice_sessions');
    snapshot.execute('PRAGMA user_version = 24');
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _CapturingGateway gateway;
  late DatabaseSnapshotService service;

  setUp(() async {
    await _resetLiveFile();

    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    gateway = _CapturingGateway();
    service = DatabaseSnapshotService(
      database: db,
      gateway: gateway,
      clock: () => _now,
    );
  });

  test('partial export copies only the selected categories', () async {
    await _seedLanguage(db, 'en', 'English');
    await service.exportPartialSnapshot({SnapshotSection.languageCatalog});
    final tempDir = await Directory.systemTemp.createTemp('partial-test-');
    addTearDown(() => tempDir.delete(recursive: true));
    final snapshotFile = File('${tempDir.path}/partial.sqlite')
      ..writeAsBytesSync(gateway.sharedBytes!);
    final restored = _openFile(snapshotFile);
    addTearDown(restored.close);

    expect(
      await restored.select(restored.learningLanguages).get(),
      hasLength(1),
    );
    // Untouched categories stay empty.
    expect(await restored.select(restored.learningPacks).get(), isEmpty);
    expect(await restored.select(restored.chatSessions).get(), isEmpty);
  });

  test('partial export can embed an encrypted key envelope', () async {
    const envelope = '{"mode":"encrypted"}';
    await service.exportPartialSnapshot({
      SnapshotSection.aiServices,
    }, encryptedApiKeyEnvelopeJson: envelope);

    final preview = await service.inspectSnapshot(
      gateway.sharedBytes!,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.hasEncryptedApiKeys, isTrue);
    expect(preview.encryptedApiKeyEnvelopeJson, envelope);
    expect(preview.availableSections, {
      SnapshotSection.aiServices,
    }, reason: 'The manifest is the source of transfer scope.');
  });

  test('partial AI-services snapshot carries Fish settings', () async {
    await db
        .into(db.fishVoices)
        .insert(
          FishVoicesCompanion.insert(
            id: 'source-fish',
            spaceId: 'guest',
            name: '导入声音',
            referenceId: 'fish-voice',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    await db
        .into(db.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: 'guest',
            fishReferenceId: const Value('fish-voice'),
            fishModel: const Value('s2-pro'),
            chatAdapterType: const Value('fish_tts'),
            pronunciationAdapterType: const Value('mimo_tts'),
            ttsDefaultsInitialized: const Value(true),
            updatedAt: _now,
          ),
        );

    await service.exportPartialSnapshot({SnapshotSection.aiServices});

    final liveFile = await resolveDatabaseFile();
    final live = AppDatabase.forTesting(NativeDatabase(liveFile));
    addTearDown(live.close);
    await live
        .into(live.fishVoices)
        .insert(
          FishVoicesCompanion.insert(
            id: 'local-fish',
            spaceId: 'guest',
            name: '本地声音',
            referenceId: 'local-voice',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    await live
        .into(live.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: 'guest',
            fishReferenceId: const Value('local-voice'),
            fishModel: const Value('s3-pro'),
            chatAdapterType: const Value('mimo_tts'),
            pronunciationAdapterType: const Value('fish_tts'),
            ttsDefaultsInitialized: const Value(true),
            updatedAt: _now,
          ),
        );

    await DatabaseSnapshotService(
      database: live,
      gateway: gateway,
    ).importPartialSnapshot(gateway.sharedBytes!, {SnapshotSection.aiServices});

    final settings = (await live.select(live.ttsSettings).get()).single;
    expect(settings.fishReferenceId, 'fish-voice');
    expect(settings.fishModel, 's2-pro');
    expect(settings.chatAdapterType, 'fish_tts');
    expect(settings.pronunciationAdapterType, 'mimo_tts');
    expect(settings.ttsDefaultsInitialized, isTrue);
    final fishVoices = await live.select(live.fishVoices).get();
    expect(fishVoices.map((voice) => voice.id), ['source-fish']);
    expect(fishVoices.single.name, '导入声音');
    expect(fishVoices.single.referenceId, 'fish-voice');
  });

  test('current v24 partial snapshot keeps an intentionally empty Fish library empty after repair', () async {
    await db
        .into(db.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: 'guest',
            fishReferenceId: const Value('legacy-ref'),
            fishModel: const Value('s2-pro'),
            updatedAt: _now,
          ),
        );
    await service.exportPartialSnapshot({SnapshotSection.aiServices});
    final bytes = gateway.sharedBytes!;
    final preview = await service.inspectSnapshot(
      bytes,
      currentSchemaVersion: db.schemaVersion,
    );
    expect(preview.sourceLackedFishVoicesTable, isFalse);

    final live = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);
    await live
        .into(live.fishVoices)
        .insert(
          FishVoicesCompanion.insert(
            id: 'stale-fish',
            spaceId: 'guest',
            name: '本地旧声音',
            referenceId: 'stale-ref',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    final liveService = DatabaseSnapshotService(
      database: live,
      gateway: gateway,
    );
    await liveService.importPartialSnapshot(bytes, {
      SnapshotSection.aiServices,
    });
    final fishVoices = FishVoiceRepository(live);
    await LocalAiSnapshotRepairer(
      voices: LocalVoiceRepository(live),
      roles: ConversationRoleRepository(live),
      fishVoices: fishVoices,
      fishSettings: FishTtsSettingsRepository(live),
    ).repairAfterImport({
      SnapshotSection.aiServices,
    }, sourceLackedFishVoicesTable: preview.sourceLackedFishVoicesTable);

    expect(await fishVoices.listVoices(SpaceId.guest()), isEmpty);
    expect(
      (await live.select(live.ttsSettings).get()).single.fishReferenceId,
      'legacy-ref',
    );
  });

  test(
    'older partial snapshot is rejected without changing local settings',
    () async {
      await service.exportPartialSnapshot({SnapshotSection.aiServices});
      final tempDir = await Directory.systemTemp.createTemp(
        'partial-v21-fish-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final oldFile = File('${tempDir.path}/v21.sqlite')
        ..writeAsBytesSync(gateway.sharedBytes!);
      final raw = sqlite3.open(oldFile.path);
      raw.execute('DROP TABLE IF EXISTS tts_settings');
      raw.execute('PRAGMA user_version = 21');
      raw.close();

      final liveFile = await resolveDatabaseFile();
      final live = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(live.close);
      await live
          .into(live.ttsSettings)
          .insert(
            TtsSettingsCompanion.insert(
              spaceId: 'guest',
              fishReferenceId: const Value('local-voice'),
              fishModel: const Value('s3-pro'),
              updatedAt: _now,
            ),
          );

      await expectLater(
        DatabaseSnapshotService(
          database: live,
          gateway: gateway,
        ).importPartialSnapshot(oldFile.readAsBytesSync(), {
          SnapshotSection.aiServices,
        }),
        throwsA(isA<SnapshotFormatException>()),
      );

      final settings = (await live.select(live.ttsSettings).get()).single;
      expect(settings.fishReferenceId, 'local-voice');
      expect(settings.fishModel, 's3-pro');
    },
  );

  test(
    'schema 23 AI-services import clears stale Fish voices before repair',
    () async {
      await db
          .into(db.ttsSettings)
          .insert(
            TtsSettingsCompanion.insert(
              spaceId: 'guest',
              fishReferenceId: const Value('legacy-ref'),
              fishModel: const Value('s2-pro'),
              updatedAt: _now,
            ),
          );
      await service.exportPartialSnapshot({SnapshotSection.aiServices});
      final v23 = await _mutateSnapshot(gateway.sharedBytes!, (snapshot) {
        snapshot.execute('DROP TABLE fish_voices');
        snapshot.execute('PRAGMA user_version = 23');
      });

      final preview = await service.inspectSnapshot(
        v23,
        currentSchemaVersion: db.schemaVersion,
      );
      expect(preview.schemaVersion, 23);
      expect(preview.sourceLackedFishVoicesTable, isTrue);
      expect(preview.availableSections, {SnapshotSection.aiServices});

      final live = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(live.close);
      final liveService = DatabaseSnapshotService(
        database: live,
        gateway: gateway,
      );
      await live
          .into(live.fishVoices)
          .insert(
            FishVoicesCompanion.insert(
              id: 'stale-fish',
              spaceId: 'guest',
              name: '本地旧声音',
              referenceId: 'stale-ref',
              createdAt: _now,
              updatedAt: _now,
            ),
          );
      await liveService.importPartialSnapshot(v23, {
        SnapshotSection.aiServices,
      });

      expect(await live.select(live.fishVoices).get(), isEmpty);
      expect(
        (await live.select(live.ttsSettings).get()).single.fishReferenceId,
        'legacy-ref',
      );

      final fishVoices = FishVoiceRepository(live);
      final repairer = LocalAiSnapshotRepairer(
        voices: LocalVoiceRepository(live),
        roles: ConversationRoleRepository(live),
        fishVoices: fishVoices,
        fishSettings: FishTtsSettingsRepository(live),
      );
      await repairer.repairAfterImport({
        SnapshotSection.aiServices,
      }, sourceLackedFishVoicesTable: preview.sourceLackedFishVoicesTable);
      var repaired = await fishVoices.listVoices(SpaceId.guest());
      expect(repaired, hasLength(1));
      expect(repaired.single.name, '默认 Fish 声音');
      expect(repaired.single.referenceId, 'legacy-ref');

      await repairer.repairAfterImport({
        SnapshotSection.aiServices,
      }, sourceLackedFishVoicesTable: preview.sourceLackedFishVoicesTable);
      repaired = await fishVoices.listVoices(SpaceId.guest());
      expect(repaired, hasLength(1));
    },
  );

  test('partial import replaces the selected category only', () async {
    final liveFile = await resolveDatabaseFile();
    final live = AppDatabase.forTesting(NativeDatabase(liveFile));
    addTearDown(live.close);

    // Snapshot contains only the language domain category with 'en'.
    await _seedLanguage(db, 'en', 'English');
    await service.exportPartialSnapshot({SnapshotSection.languageCatalog});
    final bytes = gateway.sharedBytes!;

    // Live data has a different catalog plus learning content that must
    // survive the partial import.
    await _seedLanguage(live, 'fr', 'French');
    await live
        .into(live.learningPacks)
        .insert(
          LearningPacksCompanion.insert(
            id: 'pack.local',
            version: 1,
            title: 'Local pack',
            description: const Value('desc'),
            languageCode: 'fr',
            languageName: 'French',
            languageNativeName: const Value('French'),
            contentHash: 'hash',
            isBuiltin: const Value(false),
            sourceKind: const Value(null),
            createdAt: _now,
            updatedAt: _now,
          ),
        );

    await DatabaseSnapshotService(
      database: live,
      gateway: gateway,
    ).importPartialSnapshot(bytes, {SnapshotSection.languageCatalog});

    final codes = await live
        .select(live.learningLanguages)
        .get()
        .then((rows) => rows.map((row) => row.code).toSet());
    expect(codes, {'en'});
    final packIds = await live
        .select(live.learningPacks)
        .get()
        .then((rows) => rows.map((row) => row.id).toSet());
    expect(packIds, {'pack.local'});
  });

  test(
    'partial snapshot carries reminders but preserves local AI activity',
    () async {
      await db
          .into(db.learningReminderSettings)
          .insert(
            LearningReminderSettingsCompanion.insert(
              id: 'current',
              enabled: const Value(true),
              minuteOfDay: const Value(435),
              updatedAt: Value(_now),
            ),
          );
      await db
          .into(db.localAiActivityDays)
          .insert(
            LocalAiActivityDaysCompanion.insert(
              localDate: '2026-11-05',
              firstUserMessageAt: _now,
            ),
          );
      await service.exportPartialSnapshot({SnapshotSection.learningMaterials});
      final bytes = gateway.sharedBytes!;

      final liveFile = await resolveDatabaseFile();
      final live = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(live.close);
      await live
          .into(live.learningReminderSettings)
          .insert(
            LearningReminderSettingsCompanion.insert(
              id: 'current',
              enabled: const Value(false),
              minuteOfDay: const Value(1200),
              updatedAt: Value(_now),
            ),
          );
      await live
          .into(live.localAiActivityDays)
          .insert(
            LocalAiActivityDaysCompanion.insert(
              localDate: '2026-11-04',
              firstUserMessageAt: _now,
            ),
          );

      await DatabaseSnapshotService(
        database: live,
        gateway: gateway,
      ).importPartialSnapshot(bytes, {SnapshotSection.learningMaterials});

      final reminder =
          (await live.select(live.learningReminderSettings).get()).single;
      expect(reminder.enabled, isTrue);
      expect(reminder.minuteOfDay, 435);
      expect(
        (await live.select(live.localAiActivityDays).get()).single.localDate,
        '2026-11-04',
      );
    },
  );

  test(
    'older partial snapshot is rejected without changing local rows',
    () async {
      await service.exportPartialSnapshot({SnapshotSection.learningMaterials});
      final tempDir = await Directory.systemTemp.createTemp('partial-v19-');
      addTearDown(() => tempDir.delete(recursive: true));
      final oldFile = File('${tempDir.path}/v19.sqlite')
        ..writeAsBytesSync(gateway.sharedBytes!);
      final raw = sqlite3.open(oldFile.path);
      raw.execute('DROP TABLE IF EXISTS learning_reminder_settings');
      raw.execute('DROP TABLE IF EXISTS local_ai_activity_days');
      raw.execute('PRAGMA user_version = 19');
      raw.close();

      final liveFile = await resolveDatabaseFile();
      final live = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(live.close);
      await live
          .into(live.learningReminderSettings)
          .insert(
            LearningReminderSettingsCompanion.insert(
              id: 'current',
              enabled: const Value(true),
              minuteOfDay: const Value(390),
              updatedAt: Value(_now),
            ),
          );
      await live
          .into(live.localAiActivityDays)
          .insert(
            LocalAiActivityDaysCompanion.insert(
              localDate: '2026-11-05',
              firstUserMessageAt: _now,
            ),
          );

      await expectLater(
        DatabaseSnapshotService(
          database: live,
          gateway: gateway,
        ).importPartialSnapshot(oldFile.readAsBytesSync(), {
          SnapshotSection.learningMaterials,
        }),
        throwsA(isA<SnapshotFormatException>()),
      );

      expect(
        (await live.select(live.learningReminderSettings).get()).single.enabled,
        isTrue,
      );
      expect(
        (await live.select(live.localAiActivityDays).get()).single.localDate,
        '2026-11-05',
      );
    },
  );

  test(
    'older partial snapshot is rejected before column compatibility work',
    () async {
      await seedPackChain(db, 'pack.en');
      await service.exportPartialSnapshot({SnapshotSection.learningMaterials});
      final tempDir = await Directory.systemTemp.createTemp(
        'partial-old-columns-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final oldFile = File('${tempDir.path}/v19.sqlite')
        ..writeAsBytesSync(gateway.sharedBytes!);
      final raw = sqlite3.open(oldFile.path);
      raw.execute('ALTER TABLE learning_packs DROP COLUMN relative_path');
      raw.execute('PRAGMA user_version = 19');
      raw.close();

      final liveFile = await resolveDatabaseFile();
      final live = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(live.close);
      await seedPackChain(live, 'pack.fr');

      await expectLater(
        DatabaseSnapshotService(
          database: live,
          gateway: gateway,
        ).importPartialSnapshot(oldFile.readAsBytesSync(), {
          SnapshotSection.learningMaterials,
        }),
        throwsA(isA<SnapshotFormatException>()),
      );

      final packs = await live.select(live.learningPacks).get();
      expect(packs.map((pack) => pack.id), {'pack.fr'});
    },
  );

  test(
    'partial import restores FK-linked rows and fires table updates',
    () async {
      final liveFile = await resolveDatabaseFile();
      final live = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(live.close);

      final updates = <Set<TableUpdate>>[];
      final subscription = live
          .tableUpdates(
            TableUpdateQuery.onAllTables({
              live.learningPacks,
              live.sourceWords,
              live.learningPlans,
              live.reviewEvents,
            }),
          )
          .listen(updates.add);
      addTearDown(subscription.cancel);

      // Incoming snapshot carries an FK chain: pack -> word -> plan -> event.
      await seedPackChain(db, 'pack.en');
      await service.exportPartialSnapshot({SnapshotSection.learningMaterials});
      final bytes = gateway.sharedBytes!;

      // Live data holds a different chain that must be fully replaced.
      await seedPackChain(live, 'pack.fr');

      await DatabaseSnapshotService(
        database: live,
        gateway: gateway,
      ).importPartialSnapshot(bytes, {SnapshotSection.learningMaterials});

      expect(
        await live
            .select(live.learningPacks)
            .get()
            .then((rows) => rows.map((row) => row.id).toSet()),
        {'pack.en'},
      );
      expect(
        await live
            .select(live.sourceWords)
            .get()
            .then((rows) => rows.map((row) => row.packId).toSet()),
        {'pack.en'},
      );
      expect(
        await live
            .select(live.reviewEvents)
            .get()
            .then((rows) => rows.map((row) => row.planId).toSet()),
        {'plan.pack.en'},
      );

      // customUpdate(updates:) must notify drift listeners.
      final notified = updates
          .expand((batch) => batch)
          .map((update) => update.table)
          .toSet();
      expect(
        notified,
        containsAll(['learning_packs', 'source_words', 'review_events']),
      );
    },
  );

  test(
    'learning materials snapshot excludes pronunciation cache metadata',
    () async {
      final liveFile = await resolveDatabaseFile();
      final live = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(live.close);

      await seedPackChain(db, 'pack.en');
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
              createdAt: _now,
              lastUsedAt: _now,
            ),
          );
      await service.exportPartialSnapshot({SnapshotSection.learningMaterials});

      await DatabaseSnapshotService(
        database: live,
        gateway: gateway,
      ).importPartialSnapshot(gateway.sharedBytes!, {
        SnapshotSection.learningMaterials,
      });

      expect(await live.select(live.pronunciationAudio).get(), isEmpty);
      expect(
        await live
            .select(live.learningPacks)
            .get()
            .then((rows) => rows.map((row) => row.id).toSet()),
        {'pack.en'},
      );
    },
  );

  test('learningMaterials snapshot round-trips practice graph', () async {
    await _seedSentencePracticeGraph(db);
    final gateway = _CapturingGateway();
    final service = DatabaseSnapshotService(database: db, gateway: gateway);
    await service.exportPartialSnapshot({SnapshotSection.learningMaterials});
    final bytes = gateway.sharedBytes!;

    await db.delete(db.sentencePracticeSessions).go();
    await DatabaseSnapshotService(
      database: db,
      gateway: gateway,
    ).importPartialSnapshot(bytes, {SnapshotSection.learningMaterials});

    expect(await db.select(db.sentencePracticeSessions).get(), hasLength(1));
    expect(await db.select(db.sentencePracticeItems).get(), hasLength(2));
    expect(await db.select(db.sentencePracticeAttempts).get(), hasLength(3));
  });

  test('v24 snapshot migrates to v25 with empty practice tables', () async {
    await _seedSentencePracticeGraph(db);
    final gateway = _CapturingGateway();
    final service = DatabaseSnapshotService(database: db, gateway: gateway);
    final bytes = await _v24LearningMaterialsSnapshotBytes(db, gateway);
    final preview = await service.inspectSnapshot(
      bytes,
      currentSchemaVersion: db.schemaVersion,
    );
    expect(preview.schemaVersion, 24);

    await service.importPartialSnapshot(bytes, {
      SnapshotSection.learningMaterials,
    });
    expect(await db.select(db.sentencePracticeSessions).get(), isEmpty);
  });
}

Future<void> seedPackChain(AppDatabase database, String packId) async {
  await database
      .into(database.learningPacks)
      .insert(
        LearningPacksCompanion.insert(
          id: packId,
          version: 1,
          title: packId,
          languageCode: 'en',
          languageName: 'English',
          contentHash: 'hash-$packId',
          createdAt: _now,
          updatedAt: _now,
          description: const Value('d'),
          languageNativeName: const Value('English'),
          isBuiltin: const Value(false),
          sourceKind: const Value(null),
        ),
      );
  await database
      .into(database.sourceWords)
      .insert(
        SourceWordsCompanion.insert(
          packId: packId,
          id: '$packId.word',
          sortIndex: 0,
          headword: 'study',
          senseKey: 'learning',
          definitionsJson: '["学习"]',
        ),
      );
  await database
      .into(database.learningPlans)
      .insert(
        LearningPlansCompanion.insert(
          id: 'plan.$packId',
          languageCode: 'en',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
  await database
      .into(database.reviewEvents)
      .insert(
        ReviewEventsCompanion.insert(
          id: 'event.$packId',
          planId: 'plan.$packId',
          canonicalWordKey: 'k.$packId',
          rating: 'good',
          reviewedAt: _now,
          algorithmVersion: 'fsrs-2.0.1',
          elapsedDays: 0,
          scheduledDays: 1,
          stability: 1.2,
          difficulty: 5.1,
          cardPhase: 'learning',
          reps: 1,
          lapses: 0,
          totalReviews: 1,
        ),
      );
}
