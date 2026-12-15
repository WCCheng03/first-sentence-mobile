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
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_style.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/voice_preset_catalog.dart';
import 'package:sqlite3/sqlite3.dart';

final DateTime _now = DateTime.utc(2026, 11, 5);
const Set<SnapshotSection> _configurationSections = {
  SnapshotSection.learningMaterials,
  SnapshotSection.languageCatalog,
  SnapshotSection.aiServices,
  SnapshotSection.conversationRoles,
  SnapshotSection.voicePreferences,
};

Future<void> _resetLiveFile() async {
  final liveFile = await resolveDatabaseFile();
  for (final path in [liveFile.path, '-wal', '-shm']) {
    final file = File(path);
    if (file.existsSync()) {
      file.deleteSync();
    }
  }
}

Future<void> _seedVoiceAsset(AppDatabase db, String id) {
  return db
      .into(db.voiceAssets)
      .insert(
        VoiceAssetsCompanion.insert(
          id: id,
          spaceId: 'guest',
          kind: 'cloneSample',
          relativePath: 'voices/$id.mp3',
          mimeType: 'audio/mpeg',
          sha256: 'sha-$id',
          byteSize: 42,
          createdAt: _now,
        ),
      );
}

Future<void> _seedVoiceProfile(
  AppDatabase db, {
  required String id,
  required String sourceKind,
  String pace = 'natural',
  String? sampleAssetId,
}) {
  return db
      .into(db.voiceProfiles)
      .insert(
        VoiceProfilesCompanion.insert(
          id: id,
          spaceId: 'guest',
          name: id,
          sourceKind: sourceKind,
          presetVoiceId: sourceKind == 'presetCopy'
              ? const Value('mimo_default')
              : const Value(null),
          designPrompt: sourceKind == 'design'
              ? const Value('清晰自然')
              : const Value(null),
          sampleAssetId: Value(sampleAssetId),
          playbackRate: 1,
          pace: Value(pace),
          emotion: '',
          accent: '',
          customInstruction: '',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<void> _seedLocalChat(AppDatabase db) async {
  await db
      .into(db.chatSessions)
      .insert(
        ChatSessionsCompanion.insert(
          id: 'local-session',
          spaceId: 'guest',
          title: 'Local chat',
          mode: 'general',
          voiceSnapshotJson: '{}',
          autoPlay: true,
          status: 'active',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
  await db
      .into(db.chatMessages)
      .insert(
        ChatMessagesCompanion.insert(
          id: 'local-message',
          sessionId: 'local-session',
          spaceId: 'guest',
          seq: 1,
          role: 'user',
          textValue: 'Keep this local chat',
          status: 'complete',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<Uint8List> _writeSnapshotManifest(
  Uint8List bytes,
  Set<SnapshotSection> sections,
) async {
  final tempDir = await Directory.systemTemp.createTemp('snapshot-manifest-');
  try {
    final file = File('${tempDir.path}/snapshot.sqlite')
      ..writeAsBytesSync(bytes);
    final snapshot = sqlite3.open(file.path);
    try {
      snapshot.execute(
        'CREATE TABLE IF NOT EXISTS langrage_snapshot_manifest ('
        'section TEXT PRIMARY KEY NOT NULL'
        ')',
      );
      snapshot.execute('DELETE FROM langrage_snapshot_manifest');
      final insert = snapshot.prepare(
        'INSERT INTO langrage_snapshot_manifest (section) VALUES (?)',
      );
      try {
        for (final section in sections) {
          insert.execute([section.name]);
        }
      } finally {
        insert.close();
      }
    } finally {
      snapshot.close();
    }
    return file.readAsBytesSync();
  } finally {
    await tempDir.delete(recursive: true);
  }
}

Future<Uint8List> _mutateSnapshot(
  Uint8List bytes,
  void Function(Database snapshot) mutate,
) async {
  final tempDir = await Directory.systemTemp.createTemp('snapshot-mutate-');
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _CapturingSnapshotFileGateway gateway;
  late DatabaseSnapshotService service;

  setUp(() async {
    await _resetLiveFile();

    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    gateway = _CapturingSnapshotFileGateway();
    service = DatabaseSnapshotService(database: db, gateway: gateway);
  });

  Future<Uint8List> exportBytesFrom(AppDatabase database) async {
    final liveFile = await resolveDatabaseFile();
    final tempPath = '${liveFile.path}.test-export';
    final tempFile = File(tempPath);
    if (tempFile.existsSync()) {
      tempFile.deleteSync();
    }
    await database.customStatement('VACUUM INTO ?', [tempPath]);
    final bytes = await _writeSnapshotManifest(
      tempFile.readAsBytesSync(),
      _configurationSections,
    );
    tempFile.deleteSync();
    return bytes;
  }

  Future<void> seedLanguage(AppDatabase database, String code, String name) {
    return database
        .into(database.learningLanguages)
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

  test('validateSnapshot accepts a freshly exported snapshot', () async {
    await seedLanguage(db, 'en', 'English');
    final bytes = await exportBytesFrom(db);
    await service.validateSnapshot(
      bytes,
      currentSchemaVersion: db.schemaVersion,
    );
  });

  test(
    'inspectSnapshot reports schema version and transferable sections',
    () async {
      await seedLanguage(db, 'en', 'English');
      final bytes = await exportBytesFrom(db);

      final preview = await service.inspectSnapshot(
        bytes,
        currentSchemaVersion: db.schemaVersion,
      );

      expect(preview.schemaVersion, db.schemaVersion);
      expect(preview.availableSections, _configurationSections);
    },
  );

  test('schema 28 app rejects a v29 snapshot before import', () async {
    final bytes = await exportBytesFrom(db);

    await expectLater(
      service.inspectSnapshot(bytes, currentSchemaVersion: 28),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.newerSchemaCode,
        ),
      ),
    );
  });

  test('schema 28 snapshot imports into current schema 29', () async {
    final base = await exportBytesFrom(db);
    final bytes = await _mutateSnapshot(base, (snapshot) {
      snapshot.execute('PRAGMA user_version = 28');
    });

    expect(db.schemaVersion, 29);
    final preview = await service.inspectSnapshot(
      bytes,
      currentSchemaVersion: db.schemaVersion,
    );
    expect(preview.schemaVersion, 28);
  });

  test(
    'openai_responses profile survives snapshot export and import',
    () async {
      await LlmProviderRepository(db).createProfile(
        SpaceId.guest(),
        const LlmProfileInput(
          displayName: 'Responses',
          protocol: LlmProtocol.openAiResponses,
          baseUrl: 'https://api.openai.com/v1',
          endpointPath: 'responses',
          modelId: 'gpt-test',
          authHeaderName: 'Authorization',
          authValueTemplate: 'Bearer {{apiKey}}',
        ),
      );
      final bytes = await exportBytesFrom(db);

      final target = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(target.close);
      final targetService = DatabaseSnapshotService(
        database: target,
        gateway: _NoopSnapshotFileGateway(),
      );
      await targetService.importPartialSnapshot(bytes, {
        SnapshotSection.aiServices,
      });
      final restored = await LlmProviderRepository(target)
          .listProfiles(SpaceId.guest());
      expect(restored.single.protocol, LlmProtocol.openAiResponses);
    },
  );

  test('inspectSnapshot rejects an unrelated sqlite file', () async {
    final tempDir = await Directory.systemTemp.createTemp('snapshot-foreign-');
    addTearDown(() => tempDir.delete(recursive: true));
    final database = sqlite3.open('${tempDir.path}/foreign.sqlite');
    database.execute('PRAGMA user_version = ${db.schemaVersion}');
    database.execute('CREATE TABLE learning_languages (code TEXT)');
    database.execute('CREATE TABLE unrelated (id INTEGER PRIMARY KEY)');
    database.close();
    final bytes = File('${tempDir.path}/foreign.sqlite').readAsBytesSync();

    await expectLater(
      service.inspectSnapshot(bytes, currentSchemaVersion: db.schemaVersion),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test(
    'inspectSnapshot rejects files above the configured size limit',
    () async {
      final limited = DatabaseSnapshotService(
        database: db,
        gateway: _NoopSnapshotFileGateway(),
        maxBytes: 16,
      );

      await expectLater(
        limited.inspectSnapshot(
          Uint8List(32),
          currentSchemaVersion: db.schemaVersion,
        ),
        throwsA(
          isA<SnapshotFormatException>().having(
            (error) => error.code,
            'code',
            SnapshotFormatException.fileTooLargeCode,
          ),
        ),
      );
    },
  );

  test('inspectSnapshot rejects an invalid schema version', () async {
    final bytes = await exportBytesFrom(db);
    final tempDir = await Directory.systemTemp.createTemp('snapshot-v0-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/v0.sqlite')..writeAsBytesSync(bytes);
    final raw = sqlite3.open(file.path);
    raw.execute('PRAGMA user_version = 0');
    raw.close();

    await expectLater(
      service.inspectSnapshot(
        file.readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test('inspectSnapshot rejects triggers', () async {
    final bytes = await exportBytesFrom(db);
    final tempDir = await Directory.systemTemp.createTemp('snapshot-trigger-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/trigger.sqlite')
      ..writeAsBytesSync(bytes);
    final raw = sqlite3.open(file.path);
    raw.execute(
      'CREATE TRIGGER snapshot_test_trigger AFTER INSERT ON learning_languages '
      'BEGIN SELECT 1; END',
    );
    raw.close();

    await expectLater(
      service.inspectSnapshot(
        file.readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test('inspectSnapshot rejects views', () async {
    final bytes = await exportBytesFrom(db);
    final tempDir = await Directory.systemTemp.createTemp('snapshot-view-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/view.sqlite')..writeAsBytesSync(bytes);
    final raw = sqlite3.open(file.path);
    raw.execute(
      'CREATE VIEW snapshot_test_view AS SELECT code FROM learning_languages',
    );
    raw.close();

    await expectLater(
      service.inspectSnapshot(
        file.readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.notAppSnapshotCode,
        ),
      ),
    );
  });

  test(
    'inspectSnapshot rejects a current-schema table with missing columns',
    () async {
      final bytes = await exportBytesFrom(db);
      final tempDir = await Directory.systemTemp.createTemp(
        'snapshot-columns-',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      final file = File('${tempDir.path}/columns.sqlite')
        ..writeAsBytesSync(bytes);
      final raw = sqlite3.open(file.path);
      raw.execute('ALTER TABLE learning_packs DROP COLUMN relative_path');
      raw.close();

      await expectLater(
        service.inspectSnapshot(
          file.readAsBytesSync(),
          currentSchemaVersion: db.schemaVersion,
        ),
        throwsA(
          isA<SnapshotFormatException>().having(
            (error) => error.code,
            'code',
            SnapshotFormatException.notAppSnapshotCode,
          ),
        ),
      );
    },
  );

  test('validateSnapshot rejects non-sqlite payloads', () async {
    await expectLater(
      service.validateSnapshot(
        Uint8List.fromList('not a database'.codeUnits),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>()
            .having(
              (error) => error.code,
              'code',
              SnapshotFormatException.notSqliteCode,
            )
            .having((error) => error.toString(), 'toString', '所选文件不是数据库快照文件。'),
      ),
    );
  });

  test('validateSnapshot rejects snapshots from a newer schema', () async {
    final tempDir = await Directory.systemTemp.createTemp('snapshot-ver-');
    addTearDown(() => tempDir.delete(recursive: true));
    final probe = sqlite3.open('${tempDir.path}/newer.sqlite');
    probe.execute('PRAGMA user_version = 999999');
    probe.close();
    await expectLater(
      service.validateSnapshot(
        File('${tempDir.path}/newer.sqlite').readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(
        isA<SnapshotFormatException>().having(
          (error) => error.code,
          'code',
          SnapshotFormatException.newerSchemaCode,
        ),
      ),
    );
  });

  test('replaceDatabaseFile swaps the file for a valid snapshot', () async {
    final liveFile = await resolveDatabaseFile();
    final opened = AppDatabase.forTesting(NativeDatabase(liveFile));
    addTearDown(opened.close);
    await seedLanguage(opened, 'en', 'English');
    final bytes = await exportBytesFrom(opened);

    await seedLanguage(opened, 'fr', 'French');
    await opened.close();
    await service.replaceDatabaseFile(bytes);

    final reopened = AppDatabase.forTesting(NativeDatabase(liveFile));
    addTearDown(reopened.close);
    final codes = await reopened
        .select(reopened.learningLanguages)
        .get()
        .then((rows) => rows.map((row) => row.code).toSet());
    expect(codes, {'en'});
  });

  test(
    'replaceDatabaseFile restores the previous file when the swap fails',
    () async {
      final liveFile = await resolveDatabaseFile();
      final opened = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(opened.close);
      await seedLanguage(opened, 'en', 'English');
      final bytes = await exportBytesFrom(opened);
      await opened.close();

      final renames = <String>[];
      service.renameOverride = (fromPath, toPath) async {
        renames.add('$fromPath -> $toPath');
        if (renames.length == 2) {
          throw FileSystemException('injected swap failure', toPath);
        }
        await File(fromPath).rename(toPath);
      };

      await expectLater(
        service.replaceDatabaseFile(bytes),
        throwsA(isA<FileSystemException>()),
      );
      // live->backup, incoming->live (injected failure), backup->live restore.
      expect(renames, hasLength(3));

      // The previous database is restored and still holds its data.
      final reopened = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(reopened.close);
      final codes = await reopened
          .select(reopened.learningLanguages)
          .get()
          .then((rows) => rows.map((row) => row.code).toSet());
      expect(codes, {'en'});
    },
  );

  test('schema 22 and older snapshots are rejected', () async {
    final bytes = await exportBytesFrom(db);
    final tempDir = await Directory.systemTemp.createTemp('snapshot-v22-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/v22.sqlite')..writeAsBytesSync(bytes);
    final raw = sqlite3.open(file.path);
    raw.execute('PRAGMA user_version = 22');
    raw.close();

    await expectLater(
      service.inspectSnapshot(
        file.readAsBytesSync(),
        currentSchemaVersion: db.schemaVersion,
      ),
      throwsA(isA<SnapshotFormatException>()),
    );
  });

  test(
    'schema 23 AI-services import clears destination Fish voices before repair',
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
        gateway: _NoopSnapshotFileGateway(),
      );
      final preview = await liveService.inspectSnapshot(
        v23,
        currentSchemaVersion: live.schemaVersion,
      );
      expect(preview.sourceLackedFishVoicesTable, isTrue);

      await liveService.importPartialSnapshot(v23, {
        SnapshotSection.aiServices,
      });
      expect(await live.select(live.fishVoices).get(), isEmpty);

      final fishVoices = FishVoiceRepository(live);
      await LocalAiSnapshotRepairer(
        voices: LocalVoiceRepository(live),
        roles: ConversationRoleRepository(live),
        fishVoices: fishVoices,
        fishSettings: FishTtsSettingsRepository(live),
      ).repairAfterImport({
        SnapshotSection.aiServices,
      }, sourceLackedFishVoicesTable: preview.sourceLackedFishVoicesTable);

      final repaired = await fishVoices.listVoices(SpaceId.guest());
      expect(repaired, hasLength(1));
      expect(repaired.single.name, '默认 Fish 声音');
      expect(repaired.single.referenceId, 'legacy-ref');
    },
  );

  test('current v24 full snapshot keeps an intentionally empty Fish library empty after repair', () async {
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
    await service.exportSnapshot();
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
      gateway: _NoopSnapshotFileGateway(),
    );
    await liveService.importConfigurationSnapshot(bytes);
    final fishVoices = FishVoiceRepository(live);
    await LocalAiSnapshotRepairer(
      voices: LocalVoiceRepository(live),
      roles: ConversationRoleRepository(live),
      fishVoices: fishVoices,
      fishSettings: FishTtsSettingsRepository(live),
    ).repairAfterImport(
      _configurationSections,
      sourceLackedFishVoicesTable: preview.sourceLackedFishVoicesTable,
    );

    expect(await fishVoices.listVoices(SpaceId.guest()), isEmpty);
    expect(
      (await live.select(live.ttsSettings).get()).single.fishReferenceId,
      'legacy-ref',
    );
  });

  test(
    'voice preferences exclude incoming clones and preserve local clones',
    () async {
      await _seedVoiceAsset(db, 'incoming-clone-asset');
      await _seedVoiceProfile(
        db,
        id: 'incoming-portable',
        sourceKind: 'design',
      );
      await _seedVoiceProfile(
        db,
        id: 'incoming-clone',
        sourceKind: 'clone',
        sampleAssetId: 'incoming-clone-asset',
      );
      await service.exportPartialSnapshot({SnapshotSection.voicePreferences});

      final live = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(live.close);
      await _seedVoiceAsset(live, 'local-clone-asset');
      await _seedVoiceProfile(
        live,
        id: 'local-clone',
        sourceKind: 'clone',
        sampleAssetId: 'local-clone-asset',
      );

      await DatabaseSnapshotService(
        database: live,
        gateway: _NoopSnapshotFileGateway(),
      ).importPartialSnapshot(gateway.sharedBytes!, {
        SnapshotSection.voicePreferences,
      });

      final profiles = await live.select(live.voiceProfiles).get();
      expect(
        profiles
            .where((profile) => profile.sourceKind != 'clone')
            .map((profile) => profile.id),
        ['incoming-portable'],
      );
      expect(
        profiles
            .where((profile) => profile.sourceKind == 'clone')
            .map((profile) => profile.id),
        ['local-clone'],
      );
      expect(
        (await live.select(live.voiceAssets).get()).map((asset) => asset.id),
        ['local-clone-asset'],
      );
    },
  );

  test('full import preparation merges local clone voices', () async {
    await _seedVoiceProfile(db, id: 'incoming-portable', sourceKind: 'design');
    final incomingBytes = await exportBytesFrom(db);

    final live = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);
    await _seedVoiceAsset(live, 'local-clone-asset');
    await _seedVoiceProfile(
      live,
      id: 'local-clone',
      sourceKind: 'clone',
      sampleAssetId: 'local-clone-asset',
    );

    final prepared = await DatabaseSnapshotService(
      database: live,
      gateway: _NoopSnapshotFileGateway(),
    ).prepareFullSnapshotForImport(incomingBytes);
    final tempDir = await Directory.systemTemp.createTemp('prepared-snapshot-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/prepared.sqlite')
      ..writeAsBytesSync(prepared);
    final snapshot = sqlite3.open(file.path, mode: OpenMode.readOnly);
    addTearDown(snapshot.close);

    expect(
      snapshot
          .select('SELECT id FROM voice_profiles ORDER BY id')
          .map((row) => row['id']),
      ['incoming-portable', 'local-clone'],
    );
    expect(
      snapshot
          .select('SELECT id FROM voice_assets ORDER BY id')
          .map((row) => row['id']),
      ['local-clone-asset'],
    );
  });

  test('partial configuration cannot be prepared as a full import', () async {
    await ConversationRoleRepository(db).createRole(
      SpaceId.guest(),
      ConversationRoleDraft(
        name: 'Only role',
        tagline: 'Role',
        templateId: 'patient_tutor',
        directorPrompt: 'Be patient.',
        directorFields: const DirectorFields(identity: 'Tutor'),
      ),
    );
    await service.exportPartialSnapshot({SnapshotSection.conversationRoles});

    final live = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);

    await expectLater(
      DatabaseSnapshotService(
        database: live,
        gateway: _NoopSnapshotFileGateway(),
      ).prepareFullSnapshotForImport(gateway.sharedBytes!),
      throwsA(isA<SnapshotFormatException>()),
    );
  });

  test(
    'partial configuration cannot replace the whole database file',
    () async {
      await ConversationRoleRepository(db).createRole(
        SpaceId.guest(),
        ConversationRoleDraft(
          name: 'Only role',
          tagline: 'Role',
          templateId: 'patient_tutor',
          directorPrompt: 'Be patient.',
          directorFields: const DirectorFields(identity: 'Tutor'),
        ),
      );
      await service.exportPartialSnapshot({SnapshotSection.conversationRoles});

      final liveFile = await resolveDatabaseFile();
      final live = AppDatabase.forTesting(NativeDatabase(liveFile));
      await seedLanguage(live, 'fr', 'French');
      await live.close();

      await expectLater(
        service.replaceDatabaseFile(gateway.sharedBytes!),
        throwsA(isA<SnapshotFormatException>()),
      );

      final reopened = AppDatabase.forTesting(NativeDatabase(liveFile));
      addTearDown(reopened.close);
      expect(
        (await reopened.select(reopened.learningLanguages).get()).map(
          (row) => row.code,
        ),
        ['fr'],
      );
    },
  );

  test(
    'full configuration merge preserves local chats and repairs defaults',
    () async {
      final space = SpaceId.guest();
      await ConversationRoleRepository(db).createRole(
        space,
        ConversationRoleDraft(
          name: 'Imported role',
          tagline: 'Imported',
          templateId: 'patient_tutor',
          directorPrompt: 'Use the imported role.',
          directorFields: const DirectorFields(identity: 'Tutor'),
        ),
      );
      await service.exportSnapshot();

      final live = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(live.close);
      await _seedLocalChat(live);
      final liveRoles = ConversationRoleRepository(live);
      final liveVoices = LocalVoiceRepository(live);
      final liveService = DatabaseSnapshotService(
        database: live,
        gateway: _NoopSnapshotFileGateway(),
      );

      await liveService.importConfigurationSnapshot(gateway.sharedBytes!);
      await LocalAiSnapshotRepairer(
        voices: liveVoices,
        roles: liveRoles,
        fishVoices: FishVoiceRepository(live),
        fishSettings: FishTtsSettingsRepository(live),
      ).repairAfterImport(
        _configurationSections,
        sourceLackedFishVoicesTable: false,
      );

      expect(
        (await live.select(live.chatSessions).get()).map((row) => row.id),
        ['local-session'],
      );
      expect(
        (await live.select(live.chatMessages).get()).map((row) => row.id),
        ['local-message'],
      );
      expect((await liveRoles.listRoles(space)).map((role) => role.name), [
        'Imported role',
      ]);
      expect((await liveRoles.getDefaultRole(space))!.name, 'Imported role');
      final voice = await liveVoices.getSelection(space);
      expect(voice.kind, VoiceSelectionKind.preset);
      expect(voice.presetVoiceId, defaultSystemVoiceId);
    },
  );

  test('invalid current-schema role JSON aborts the whole import', () async {
    final space = SpaceId.guest();
    final sourceRoles = ConversationRoleRepository(db);
    await sourceRoles.createRole(
      space,
      ConversationRoleDraft(
        name: '导入角色',
        tagline: '测试',
        templateId: 'patient_tutor',
        directorPrompt: '请耐心对话。',
        directorFields: DirectorFields(
          identity: '学习伙伴',
          stylePresetId: relaxedCasualStyleId,
        ),
      ),
    );
    await service.exportPartialSnapshot({SnapshotSection.conversationRoles});

    final tempDir = await Directory.systemTemp.createTemp('invalid-role-json-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/invalid-role.sqlite')
      ..writeAsBytesSync(gateway.sharedBytes!);

    final live = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);
    final liveRoles = ConversationRoleRepository(live);
    await liveRoles.createRole(
      space,
      ConversationRoleDraft(
        name: '原有角色',
        tagline: '保留',
        templateId: 'patient_tutor',
        directorPrompt: '原有提示词。',
        directorFields: DirectorFields(identity: '原角色'),
      ),
    );
    final originalRoles = await liveRoles.listRoles(space);
    final liveService = DatabaseSnapshotService(
      database: live,
      gateway: _NoopSnapshotFileGateway(),
    );

    for (final invalidJson in [
      '{not-json',
      '{"identity":42}',
      '{"responseLength":42}',
      '{"responseLength":"unknown"}',
      '{"initiative":"shouting"}',
      '{"followUp":false}',
      '{"humor":"always"}',
      '{"correction":[]}',
    ]) {
      final raw = sqlite3.open(file.path);
      raw.execute('UPDATE conversation_roles SET director_fields_json = ?', [
        invalidJson,
      ]);
      raw.close();

      await expectLater(
        liveService.importPartialSnapshot(file.readAsBytesSync(), {
          SnapshotSection.conversationRoles,
        }),
        throwsA(isA<SnapshotFormatException>()),
      );
    }

    expect(
      (await liveRoles.listRoles(space)).map((role) => role.id),
      originalRoles.map((role) => role.id),
    );
  });

  test(
    'missing required role fields abort before replacing local roles',
    () async {
      final space = SpaceId.guest();
      await ConversationRoleRepository(db).createRole(
        space,
        ConversationRoleDraft(
          name: '导入角色',
          tagline: '测试',
          templateId: 'patient_tutor',
          directorPrompt: '请耐心对话。',
          directorFields: const DirectorFields(
            identity: '学习伙伴',
            stylePresetId: relaxedCasualStyleId,
          ),
        ),
      );
      await service.exportPartialSnapshot({SnapshotSection.conversationRoles});
      final baseBytes = gateway.sharedBytes!;

      final live = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(live.close);
      final liveRoles = ConversationRoleRepository(live);
      final original = await liveRoles.createRole(
        space,
        ConversationRoleDraft(
          name: '原有角色',
          tagline: '保留',
          templateId: 'patient_tutor',
          directorPrompt: '原有提示词。',
          directorFields: const DirectorFields(identity: '原角色'),
        ),
      );
      final liveService = DatabaseSnapshotService(
        database: live,
        gateway: _NoopSnapshotFileGateway(),
      );
      final tempDir = await Directory.systemTemp.createTemp(
        'missing-role-field-',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final mutations = <(String, List<Object?>)>[
        ('UPDATE conversation_roles SET name = ?', ['']),
        ('UPDATE conversation_roles SET template_id = ?', ['']),
        ('UPDATE conversation_roles SET director_prompt = ?', ['']),
        (
          'UPDATE conversation_roles SET director_fields_json = ?',
          ['{"identity":""}'],
        ),
      ];
      for (var index = 0; index < mutations.length; index++) {
        final file = File('${tempDir.path}/invalid-$index.sqlite')
          ..writeAsBytesSync(baseBytes);
        final raw = sqlite3.open(file.path);
        final mutation = mutations[index];
        raw.execute(mutation.$1, mutation.$2);
        raw.close();

        await expectLater(
          liveService.importPartialSnapshot(file.readAsBytesSync(), {
            SnapshotSection.conversationRoles,
          }),
          throwsA(isA<SnapshotFormatException>()),
        );
        expect((await liveRoles.listRoles(space)).single.id, original.id);
      }
    },
  );

  test('unknown preset ids abort before replacing local voices', () async {
    await _seedVoiceProfile(db, id: 'unknown-preset', sourceKind: 'presetCopy');
    await service.exportPartialSnapshot({SnapshotSection.voicePreferences});
    final tempDir = await Directory.systemTemp.createTemp('unknown-preset-');
    addTearDown(() => tempDir.delete(recursive: true));
    final file = File('${tempDir.path}/unknown-preset.sqlite')
      ..writeAsBytesSync(gateway.sharedBytes!);
    final raw = sqlite3.open(file.path);
    raw.execute('UPDATE voice_profiles SET preset_voice_id = ? WHERE id = ?', [
      'missing-system-preset',
      'unknown-preset',
    ]);
    raw.close();

    final live = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);
    await _seedVoiceProfile(live, id: 'original-voice', sourceKind: 'design');
    final liveService = DatabaseSnapshotService(
      database: live,
      gateway: _NoopSnapshotFileGateway(),
    );

    await expectLater(
      liveService.importPartialSnapshot(file.readAsBytesSync(), {
        SnapshotSection.voicePreferences,
      }),
      throwsA(isA<SnapshotFormatException>()),
    );
    expect(
      (await live.select(live.voiceProfiles).get()).single.id,
      'original-voice',
    );
  });

  test('invalid current-schema voice data aborts the whole import', () async {
    await _seedVoiceProfile(
      db,
      id: 'invalid-pace',
      sourceKind: 'design',
      pace: 'warp-speed',
    );
    await service.exportPartialSnapshot({SnapshotSection.voicePreferences});

    final live = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(live.close);
    await _seedVoiceProfile(live, id: 'original-voice', sourceKind: 'design');

    await expectLater(
      DatabaseSnapshotService(
        database: live,
        gateway: _NoopSnapshotFileGateway(),
      ).importPartialSnapshot(gateway.sharedBytes!, {
        SnapshotSection.voicePreferences,
      }),
      throwsA(isA<SnapshotFormatException>()),
    );

    expect((await live.select(live.voiceProfiles).get()).map((row) => row.id), [
      'original-voice',
    ]);
  });

  test(
    'dangling clone voice asset aborts before deleting local voices',
    () async {
      await _seedVoiceProfile(
        db,
        id: 'dangling-clone',
        sourceKind: 'clone',
        sampleAssetId: 'missing-asset',
      );
      final incoming = await _writeSnapshotManifest(await exportBytesFrom(db), {
        SnapshotSection.voicePreferences,
      });

      final live = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(live.close);
      await _seedVoiceProfile(live, id: 'original-voice', sourceKind: 'design');

      await expectLater(
        DatabaseSnapshotService(
          database: live,
          gateway: _NoopSnapshotFileGateway(),
        ).importPartialSnapshot(incoming, {SnapshotSection.voicePreferences}),
        throwsA(isA<SnapshotFormatException>()),
      );

      expect(
        (await live.select(live.voiceProfiles).get()).map((row) => row.id),
        ['original-voice'],
      );
    },
  );

  test('repairer creates 学习搭子 and repairs default pointers', () async {
    final space = SpaceId.guest();
    await db
        .into(db.voiceSettings)
        .insert(
          VoiceSettingsCompanion.insert(
            spaceId: space.value,
            enabledKind: 'custom',
            enabledPresetVoiceId: const Value(null),
            enabledProfileId: const Value('missing-profile'),
            updatedAt: _now,
          ),
        );
    final voices = LocalVoiceRepository(db);
    final roles = ConversationRoleRepository(db);
    final repairer = LocalAiSnapshotRepairer(
      voices: voices,
      roles: roles,
      fishVoices: FishVoiceRepository(db),
      fishSettings: FishTtsSettingsRepository(db),
    );

    await repairer.repairAfterImport({
      SnapshotSection.conversationRoles,
      SnapshotSection.voicePreferences,
    }, sourceLackedFishVoicesTable: false);

    final importedRoles = await roles.listRoles(space);
    expect(importedRoles, hasLength(1));
    expect(importedRoles.single.name, '学习搭子');
    expect((await roles.getDefaultRole(space))!.id, importedRoles.single.id);
    final selection = await voices.getSelection(space);
    expect(selection.kind, VoiceSelectionKind.preset);
    expect(selection.presetVoiceId, defaultSystemVoiceId);
  });
}

final class _NoopSnapshotFileGateway implements SnapshotFileGateway {
  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

final class _CapturingSnapshotFileGateway implements SnapshotFileGateway {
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
