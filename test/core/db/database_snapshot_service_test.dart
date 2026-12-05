import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/conversation_role.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:sqlite3/sqlite3.dart';

final DateTime _now = DateTime.utc(2026, 11, 5, 9);
const String _chatSentinel = 'CHAT_SECRET_SENTINEL_10';
const Set<SnapshotSection> _configurationSections = {
  SnapshotSection.learningMaterials,
  SnapshotSection.languageCatalog,
  SnapshotSection.aiServices,
  SnapshotSection.conversationRoles,
  SnapshotSection.voicePreferences,
};

final class _FakeSnapshotFileGateway implements SnapshotFileGateway {
  String? sharedName;
  Uint8List? sharedBytes;
  int shareCalls = 0;

  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    shareCalls++;
    sharedName = fileName;
    sharedBytes = bytes;
  }
}

final class _AfterSelectInterceptor extends QueryInterceptor {
  _AfterSelectInterceptor({required this.matches, required this.onMatch});

  final bool Function(String statement) matches;
  final Future<void> Function() onMatch;
  bool enabled = false;
  bool didRun = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    if (enabled && !didRun && matches(statement)) {
      didRun = true;
      await onMatch();
    }
    return rows;
  }
}

Future<void> _seedVoiceProfile(
  AppDatabase db, {
  required String id,
  required String sourceKind,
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
          emotion: '',
          accent: '',
          customInstruction: '',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<void> _seedChatHistory(AppDatabase db) async {
  await db
      .into(db.chatSessions)
      .insert(
        ChatSessionsCompanion.insert(
          id: 'chat-session',
          spaceId: 'guest',
          title: _chatSentinel,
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
          id: 'chat-message',
          sessionId: 'chat-session',
          spaceId: 'guest',
          seq: 1,
          role: 'user',
          textValue: _chatSentinel,
          status: 'complete',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
  await db.batch((batch) {
    batch.insertAll(db.chatMessages, [
      for (var index = 0; index < 200; index++)
        ChatMessagesCompanion.insert(
          id: 'chat-message-$index',
          sessionId: 'chat-session',
          spaceId: 'guest',
          seq: index + 2,
          role: 'assistant',
          textValue: '$_chatSentinel-$index-${'x' * 200}',
          status: 'complete',
          createdAt: _now,
          updatedAt: _now,
        ),
    ]);
  });
  await db
      .into(db.audioSegments)
      .insert(
        AudioSegmentsCompanion.insert(
          id: 'chat-audio',
          sessionId: 'chat-session',
          messageId: 'chat-message',
          spaceId: 'guest',
          seq: 1,
          textValue: _chatSentinel,
          status: 'ready',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
  await db
      .into(db.contextSummaries)
      .insert(
        ContextSummariesCompanion.insert(
          id: 'chat-context',
          spaceId: 'guest',
          sessionId: 'chat-session',
          throughSeq: 1,
          summary: _chatSentinel,
          createdAt: _now,
          updatedAt: _now,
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
  await db
      .into(db.syncState)
      .insert(
        SyncStateCompanion.insert(
          key: 'local_ai.chat_cache.secret',
          value: const Value(_chatSentinel),
          updatedAt: Value(_now),
        ),
      );
}

Future<T> _inSnapshot<T>(
  Uint8List bytes,
  T Function(Database snapshot) read,
) async {
  final tempDir = await Directory.systemTemp.createTemp('snapshot-rows-');
  try {
    final file = File('${tempDir.path}/snapshot.sqlite')
      ..writeAsBytesSync(bytes);
    final snapshot = sqlite3.open(file.path, mode: OpenMode.readOnly);
    try {
      return read(snapshot);
    } finally {
      snapshot.close();
    }
  } finally {
    await tempDir.delete(recursive: true);
  }
}

Future<Uint8List> _withSnapshotManifest(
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
  late _FakeSnapshotFileGateway gateway;
  late DatabaseSnapshotService service;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    gateway = _FakeSnapshotFileGateway();
    service = DatabaseSnapshotService(
      database: db,
      gateway: gateway,
      clock: () => _now,
    );
  });

  test(
    'exportSnapshot shares a consistent sqlite file of the live data',
    () async {
      await db
          .into(db.learningLanguages)
          .insert(
            LearningLanguagesCompanion.insert(
              code: 'en',
              name: 'English',
              nativeName: const Value('English'),
              createdAt: _now,
              updatedAt: _now,
            ),
          );

      await service.exportSnapshot();

      expect(gateway.shareCalls, 1);
      expect(gateway.sharedName, 'langrage-snapshot-20261105-090000.sqlite');
      final bytes = gateway.sharedBytes!;
      expect(
        bytes.sublist(0, 16),
        Uint8List.fromList('SQLite format 3\x00'.codeUnits),
      );

      // The snapshot file opens as a complete database with the seeded rows.
      final tempDir = await Directory.systemTemp.createTemp('snapshot-test-');
      addTearDown(() async => tempDir.delete(recursive: true));
      final restored = File('${tempDir.path}/snapshot.sqlite')
        ..writeAsBytesSync(bytes);
      final copy = AppDatabase.forTesting(NativeDatabase(restored));
      addTearDown(copy.close);
      final languages = await copy.select(copy.learningLanguages).get();
      expect(languages.single.code, 'en');
    },
  );

  test('exportSnapshot cleans up its temporary file', () async {
    final liveFile = await resolveDatabaseFile();
    await service.exportSnapshot();
    expect(File('${liveFile.path}.config-src-tmp').existsSync(), isFalse);
    expect(File('${liveFile.path}.config-out-tmp').existsSync(), isFalse);
  });

  test('exportSnapshot never writes a full database source copy', () async {
    final liveFile = await resolveDatabaseFile();
    final sourcePath = '${liveFile.path}.config-src-tmp';
    final sourceFile = File(sourcePath);
    if (sourceFile.existsSync()) {
      sourceFile.deleteSync();
    }
    final blockedSource = Directory(sourcePath);
    if (blockedSource.existsSync()) {
      blockedSource.deleteSync(recursive: true);
    }
    blockedSource.createSync(recursive: true);
    addTearDown(() {
      if (blockedSource.existsSync()) {
        blockedSource.deleteSync(recursive: true);
      }
    });

    await service.exportSnapshot();

    expect(gateway.shareCalls, 1);
    expect(gateway.sharedBytes, isNotNull);
  });

  test('exportSnapshot embeds an encrypted key envelope', () async {
    const envelope = '{"mode":"encrypted"}';
    await service.exportSnapshot(encryptedApiKeyEnvelopeJson: envelope);

    final preview = await service.inspectSnapshot(
      gateway.sharedBytes!,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.hasEncryptedApiKeys, isTrue);
    expect(preview.encryptedApiKeyEnvelopeJson, envelope);
  });

  test('snapshots without the metadata table have no envelope', () async {
    await service.exportSnapshot();

    final preview = await service.inspectSnapshot(
      gateway.sharedBytes!,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.hasEncryptedApiKeys, isFalse);
    expect(preview.encryptedApiKeyEnvelopeJson, isNull);
  });

  test(
    'full configuration export excludes chat data and records scope',
    () async {
      await _seedChatHistory(db);

      await service.exportSnapshot();

      final preview = await service.inspectSnapshot(
        gateway.sharedBytes!,
        currentSchemaVersion: db.schemaVersion,
      );
      expect(preview.availableSections, _configurationSections);

      await _inSnapshot(gateway.sharedBytes!, (snapshot) {
        final tableNames = snapshot
            .select("SELECT name FROM sqlite_master WHERE type = 'table'")
            .map((row) => row['name'])
            .toSet();
        expect(tableNames, contains('langrage_snapshot_manifest'));
        expect(
          snapshot
              .select(
                'SELECT section FROM langrage_snapshot_manifest '
                'ORDER BY section',
              )
              .map((row) => row['section'])
              .toSet(),
          _configurationSections.map((section) => section.name).toSet(),
        );
        for (final table in [
          'chat_sessions',
          'chat_messages',
          'audio_segments',
          'context_summaries',
          'local_ai_activity_days',
        ]) {
          expect(
            snapshot
                .select('SELECT COUNT(*) AS count FROM "$table"')
                .first['count'],
            0,
            reason: '$table must not be present in configuration exports',
          );
        }
        expect(
          snapshot.select(
            "SELECT value FROM sync_state "
            "WHERE key = 'local_ai.chat_cache.secret'",
          ),
          isEmpty,
        );
      });
      expect(
        String.fromCharCodes(gateway.sharedBytes!),
        isNot(contains(_chatSentinel)),
        reason: 'Full configuration export must never copy chat bytes.',
      );
    },
  );

  test('configuration export carries named Fish voices', () async {
    await db
        .into(db.fishVoices)
        .insert(
          FishVoicesCompanion.insert(
            id: 'fish-voice-id',
            spaceId: 'guest',
            name: '旁白声音',
            referenceId: 'fish-reference-id',
            createdAt: _now,
            updatedAt: _now,
          ),
        );

    await service.exportSnapshot();

    await _inSnapshot(gateway.sharedBytes!, (snapshot) {
      final rows = snapshot.select(
        'SELECT id, space_id, name, reference_id FROM fish_voices',
      );
      expect(rows, hasLength(1));
      expect(rows.single['id'], 'fish-voice-id');
      expect(rows.single['space_id'], 'guest');
      expect(rows.single['name'], '旁白声音');
      expect(rows.single['reference_id'], 'fish-reference-id');
    });
  });

  test('partial export manifest exposes only the requested section', () async {
    await db
        .into(db.learningLanguages)
        .insert(
          LearningLanguagesCompanion.insert(
            code: 'en',
            name: 'English',
            nativeName: const Value('English'),
            createdAt: _now,
            updatedAt: _now,
          ),
        );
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

    final preview = await service.inspectSnapshot(
      gateway.sharedBytes!,
      currentSchemaVersion: db.schemaVersion,
    );
    expect(preview.availableSections, {SnapshotSection.conversationRoles});
    await _inSnapshot(gateway.sharedBytes!, (snapshot) {
      expect(
        snapshot
            .select(
              'SELECT section FROM langrage_snapshot_manifest '
              'ORDER BY section',
            )
            .map((row) => row['section']),
        ['conversationRoles'],
      );
    });
  });

  test('role export strips legacy voice and clone fields', () async {
    final role = await ConversationRoleRepository(db).createRole(
      SpaceId.guest(),
      ConversationRoleDraft(
        name: 'Text only',
        tagline: 'Role',
        templateId: 'patient_tutor',
        directorPrompt: 'Be patient.',
        directorFields: const DirectorFields(identity: 'Tutor'),
      ),
    );
    await (db.update(
      db.conversationRoles,
    )..where((table) => table.id.equals(role.id))).write(
      ConversationRolesCompanion(
        sourceKind: const Value('clone'),
        presetVoiceId: const Value('legacy-preset'),
        designPrompt: const Value('legacy design'),
        sampleAssetId: const Value('legacy-clone-asset'),
        playbackRate: const Value(0.7),
        pace: const Value('slow'),
        emotion: const Value('克制'),
        accent: const Value('粤语'),
        role: const Value('旁白'),
        customInstruction: const Value('句尾放轻'),
      ),
    );

    await service.exportPartialSnapshot({SnapshotSection.conversationRoles});

    await _inSnapshot(gateway.sharedBytes!, (snapshot) {
      final row = snapshot
          .select(
            'SELECT source_kind, preset_voice_id, design_prompt, '
            'sample_asset_id, playback_rate, pace, emotion, accent, role, '
            'custom_instruction FROM conversation_roles',
          )
          .single;
      expect(row['source_kind'], 'unassigned');
      expect(row['preset_voice_id'], isNull);
      expect(row['design_prompt'], isNull);
      expect(row['sample_asset_id'], isNull);
      expect(row['playback_rate'], 1.0);
      expect(row['pace'], 'natural');
      expect(row['emotion'], isEmpty);
      expect(row['accent'], isEmpty);
      expect(row['role'], isEmpty);
      expect(row['custom_instruction'], isEmpty);
    });
  });

  test('partial export silently excludes chat records', () async {
    await _seedChatHistory(db);
    await db
        .into(db.learningLanguages)
        .insert(
          LearningLanguagesCompanion.insert(
            code: 'en',
            name: 'English',
            nativeName: const Value('English'),
            createdAt: _now,
            updatedAt: _now,
          ),
        );

    await service.exportPartialSnapshot({
      SnapshotSection.chatRecords,
      SnapshotSection.languageCatalog,
    });

    final preview = await service.inspectSnapshot(
      gateway.sharedBytes!,
      currentSchemaVersion: db.schemaVersion,
    );
    expect(preview.availableSections, {SnapshotSection.languageCatalog});
    await _inSnapshot(gateway.sharedBytes!, (snapshot) {
      for (final table in [
        'chat_sessions',
        'chat_messages',
        'audio_segments',
        'context_summaries',
        'local_ai_activity_days',
      ]) {
        expect(
          snapshot
              .select('SELECT COUNT(*) AS count FROM "$table"')
              .first['count'],
          0,
          reason: '$table must not be present in configuration exports',
        );
      }
      expect(
        snapshot.select('PRAGMA freelist_count').first.values.first,
        0,
        reason:
            'Configuration export must be built without copying chat pages.',
      );
    });
    expect(
      String.fromCharCodes(gateway.sharedBytes!),
      isNot(contains(_chatSentinel)),
      reason: 'Deleted chat rows must not remain in SQLite free pages.',
    );
  });

  test('full export excludes clone profiles and voice assets', () async {
    await db
        .into(db.voiceAssets)
        .insert(
          VoiceAssetsCompanion.insert(
            id: 'clone-asset',
            spaceId: 'guest',
            kind: 'cloneSample',
            relativePath: 'voices/clone-asset.mp3',
            mimeType: 'audio/mpeg',
            sha256: 'sha-clone-asset',
            byteSize: 42,
            createdAt: _now,
          ),
        );
    await _seedVoiceProfile(db, id: 'portable-profile', sourceKind: 'design');
    await _seedVoiceProfile(
      db,
      id: 'clone-profile',
      sourceKind: 'clone',
      sampleAssetId: 'clone-asset',
    );

    await service.exportSnapshot();

    final tempDir = await Directory.systemTemp.createTemp('snapshot-clones-');
    addTearDown(() => tempDir.delete(recursive: true));
    final snapshotFile = File('${tempDir.path}/snapshot.sqlite')
      ..writeAsBytesSync(gateway.sharedBytes!);
    final snapshot = sqlite3.open(snapshotFile.path, mode: OpenMode.readOnly);
    addTearDown(snapshot.close);
    expect(
      snapshot
          .select('SELECT id FROM voice_profiles ORDER BY id')
          .map((row) => row['id']),
      ['portable-profile'],
    );
    expect(snapshot.select('SELECT id FROM voice_assets'), isEmpty);
    expect(await service.countCloneVoicesForExport(), 1);
  });

  test(
    'configuration export reads voice profiles and settings in one snapshot',
    () async {
      final tempDirectory = await Directory.systemTemp.createTemp(
        'snapshot-live-transaction-',
      );
      final databaseFile = File('${tempDirectory.path}/live.sqlite');
      late final Future<void> Function() writeAfterProfileRead;
      final interceptor = _AfterSelectInterceptor(
        matches: (statement) => statement.contains('FROM "voice_profiles"'),
        onMatch: () => writeAfterProfileRead(),
      );
      final initializer = sqlite3.open(databaseFile.path);
      initializer.execute('PRAGMA journal_mode = WAL');
      initializer.close();
      final liveDatabase = AppDatabase.forTesting(
        NativeDatabase(databaseFile).interceptWith(interceptor),
      );
      final writer = sqlite3.open(databaseFile.path);
      addTearDown(() async {
        writer.close();
        await liveDatabase.close();
        await tempDirectory.delete(recursive: true);
      });

      await _seedVoiceProfile(
        liveDatabase,
        id: 'profile-a',
        sourceKind: 'design',
      );
      await liveDatabase
          .into(liveDatabase.voiceSettings)
          .insert(
            VoiceSettingsCompanion.insert(
              spaceId: 'guest',
              enabledKind: 'custom',
              enabledProfileId: const Value('profile-a'),
              updatedAt: _now,
            ),
          );

      writeAfterProfileRead = () async {
        writer.execute('PRAGMA busy_timeout = 5000');
        writer.execute('BEGIN IMMEDIATE');
        try {
          writer.execute(
            'UPDATE voice_profiles SET id = ?, name = ? WHERE id = ?',
            ['profile-b', 'profile-b', 'profile-a'],
          );
          writer.execute(
            'UPDATE voice_settings SET enabled_profile_id = ? '
            'WHERE space_id = ?',
            ['profile-b', 'guest'],
          );
          writer.execute('COMMIT');
        } on Object {
          writer.execute('ROLLBACK');
          rethrow;
        }
      };
      final journalMode = await liveDatabase
          .customSelect('PRAGMA journal_mode')
          .getSingle();
      expect(journalMode.data.values.single, 'wal');
      interceptor.enabled = true;
      final liveService = DatabaseSnapshotService(
        database: liveDatabase,
        gateway: gateway,
        clock: () => _now,
      );

      await liveService.exportPartialSnapshot({
        SnapshotSection.voicePreferences,
      });

      expect(interceptor.didRun, isTrue);
      final preview = await liveService.inspectSnapshot(
        gateway.sharedBytes!,
        currentSchemaVersion: liveDatabase.schemaVersion,
      );
      expect(preview.availableSections, {SnapshotSection.voicePreferences});
    },
  );

  test('snapshot preview reports excluded clone voice count', () async {
    await db
        .into(db.voiceAssets)
        .insert(
          VoiceAssetsCompanion.insert(
            id: 'local-clone-asset',
            spaceId: 'guest',
            kind: 'cloneSample',
            relativePath: 'voices/local-clone-asset.mp3',
            mimeType: 'audio/mpeg',
            sha256: 'sha-local-clone-asset',
            byteSize: 42,
            createdAt: _now,
          ),
        );
    await _seedVoiceProfile(
      db,
      id: 'clone-profile',
      sourceKind: 'clone',
      sampleAssetId: 'local-clone-asset',
    );
    final liveFile = await resolveDatabaseFile();
    final tempPath = '${liveFile.path}.clone-preview-test';
    await db.customStatement('VACUUM INTO ?', [tempPath]);
    final bytes = await _withSnapshotManifest(
      await File(tempPath).readAsBytes(),
      _configurationSections,
    );
    addTearDown(() => File(tempPath).delete());

    final preview = await service.inspectSnapshot(
      bytes,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.excludedCloneVoiceCount, 1);
  });

  test('inspectSnapshot rejects corrupt Fish voice data', () async {
    await db
        .into(db.fishVoices)
        .insert(
          FishVoicesCompanion.insert(
            id: 'fish-voice-id',
            spaceId: 'guest',
            name: 'Test Fish',
            referenceId: 'fish-ref',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
    await service.exportPartialSnapshot({SnapshotSection.aiServices});
    final valid = gateway.sharedBytes!;

    final cases = <(String, void Function(Database))>[
      (
        'empty name',
        (snapshot) {
          snapshot.execute(
            "UPDATE fish_voices SET name = '   ' WHERE id = 'fish-voice-id'",
          );
        },
      ),
      (
        'empty reference id',
        (snapshot) {
          snapshot.execute(
            "UPDATE fish_voices SET reference_id = '   ' "
            "WHERE id = 'fish-voice-id'",
          );
        },
      ),
      (
        'duplicate normalized name',
        (snapshot) {
          snapshot.execute(
            'INSERT INTO fish_voices '
            '(id, space_id, name, reference_id, created_at, updated_at) '
            'VALUES (?, ?, ?, ?, ?, ?)',
            [
              'fish-voice-2',
              'guest',
              ' test fish ',
              'fish-ref-2',
              _now.millisecondsSinceEpoch ~/ 1000,
              _now.millisecondsSinceEpoch ~/ 1000,
            ],
          );
        },
      ),
      (
        'duplicate reference id in one space',
        (snapshot) {
          snapshot.execute('DROP TABLE fish_voices');
          snapshot.execute(
            'CREATE TABLE fish_voices ('
            'id TEXT NOT NULL, space_id TEXT NOT NULL, name TEXT NOT NULL, '
            'reference_id TEXT NOT NULL, created_at INTEGER NOT NULL, '
            'updated_at INTEGER NOT NULL)',
          );
          final insert = snapshot.prepare(
            'INSERT INTO fish_voices '
            '(id, space_id, name, reference_id, created_at, updated_at) '
            'VALUES (?, ?, ?, ?, ?, ?)',
          );
          try {
            final timestamp = _now.millisecondsSinceEpoch ~/ 1000;
            insert.execute([
              'fish-voice-1',
              'guest',
              'Voice One',
              'fish-ref',
              timestamp,
              timestamp,
            ]);
            insert.execute([
              'fish-voice-2',
              'guest',
              'Voice Two',
              ' fish-ref ',
              timestamp,
              timestamp,
            ]);
          } finally {
            insert.close();
          }
        },
      ),
      (
        'duplicate Fish voice id',
        (snapshot) {
          snapshot.execute('DROP TABLE fish_voices');
          snapshot.execute(
            'CREATE TABLE fish_voices ('
            'id TEXT NOT NULL, space_id TEXT NOT NULL, name TEXT NOT NULL, '
            'reference_id TEXT NOT NULL, created_at INTEGER NOT NULL, '
            'updated_at INTEGER NOT NULL)',
          );
          final insert = snapshot.prepare(
            'INSERT INTO fish_voices '
            '(id, space_id, name, reference_id, created_at, updated_at) '
            'VALUES (?, ?, ?, ?, ?, ?)',
          );
          try {
            final timestamp = _now.millisecondsSinceEpoch ~/ 1000;
            insert.execute([
              'fish-voice-id',
              'guest',
              'Voice One',
              'fish-ref-1',
              timestamp,
              timestamp,
            ]);
            insert.execute([
              'fish-voice-id',
              'guest',
              'Voice Two',
              'fish-ref-2',
              timestamp,
              timestamp,
            ]);
          } finally {
            insert.close();
          }
        },
      ),
    ];

    for (final (description, mutate) in cases) {
      final corrupt = await _mutateSnapshot(valid, mutate);
      await expectLater(
        service.inspectSnapshot(
          corrupt,
          currentSchemaVersion: db.schemaVersion,
        ),
        throwsA(
          isA<SnapshotFormatException>()
              .having(
                (error) => error.code,
                'code',
                SnapshotFormatException.corruptCode,
              )
              .having(
                (error) => error.toString(),
                'message',
                '快照中的 Fish 声音数据已损坏，无法导入。',
              ),
        ),
        reason: description,
      );
    }
  });

  test('withoutTransferApiKeys removes the metadata table', () async {
    const envelope = '{"mode":"encrypted"}';
    await service.exportSnapshot(encryptedApiKeyEnvelopeJson: envelope);

    final sanitized = await service.withoutTransferApiKeys(
      gateway.sharedBytes!,
    );
    final preview = await service.inspectSnapshot(
      sanitized,
      currentSchemaVersion: db.schemaVersion,
    );

    expect(preview.hasEncryptedApiKeys, isFalse);
  });
}
