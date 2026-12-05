import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';

const _oldVoiceProfilesSql = '''
  CREATE TABLE voice_profiles (
    id TEXT NOT NULL PRIMARY KEY,
    space_id TEXT NOT NULL,
    name TEXT NOT NULL,
    source_kind TEXT NOT NULL,
    preset_voice_id TEXT,
    design_prompt TEXT,
    sample_asset_id TEXT,
    playback_rate REAL NOT NULL,
    emotion TEXT NOT NULL,
    accent TEXT NOT NULL,
    custom_instruction TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )
''';

const _oldVoicePresetSettingsSql = '''
  CREATE TABLE voice_preset_settings (
    space_id TEXT NOT NULL,
    preset_voice_id TEXT NOT NULL,
    playback_rate REAL NOT NULL,
    emotion TEXT NOT NULL,
    accent TEXT NOT NULL,
    custom_instruction TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (space_id, preset_voice_id)
  )
''';

void main() {
  test(
    'schema v13 creates every local AI table with new metadata columns',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      expect(db.schemaVersion, 24);
      expect(await db.select(db.voiceProfiles).get(), isEmpty);
      expect(await db.select(db.voiceSettings).get(), isEmpty);
      expect(await db.select(db.voicePresetSettings).get(), isEmpty);
      expect(await db.select(db.voiceAssets).get(), isEmpty);
      expect(await db.select(db.chatSessions).get(), isEmpty);
      expect(await db.select(db.chatMessages).get(), isEmpty);
      expect(await db.select(db.audioSegments).get(), isEmpty);
      expect(await db.select(db.contextSummaries).get(), isEmpty);

      Future<Map<String, Map<String, Object?>>> tableInfo(String table) async {
        final rows = await db.customSelect('PRAGMA table_info($table)').get();
        return {
          for (final row in rows)
            row.read<String>('name'): {
              'type': row.read<String>('type'),
              'notnull': row.read<int>('notnull'),
              'dflt': row.read<String?>('dflt_value'),
            },
        };
      }

      final sessionColumns = await tableInfo('chat_sessions');
      expect(sessionColumns['conversation_number']?['type'], 'INTEGER');
      expect(sessionColumns['conversation_number']?['notnull'], 0);
      expect(sessionColumns['scene_json']?['type'], 'TEXT');
      expect(sessionColumns['scene_json']?['notnull'], 0);
      expect(sessionColumns['scene_confirmed_at']?['type'], 'INTEGER');
      expect(sessionColumns['scene_confirmed_at']?['notnull'], 0);
      expect(sessionColumns['scene_opening_message_id']?['type'], 'TEXT');
      expect(sessionColumns['scene_opening_message_id']?['notnull'], 0);

      final messageColumns = await tableInfo('chat_messages');
      expect(messageColumns['input_mode']?['type'], 'TEXT');
      expect(messageColumns['input_mode']?['notnull'], 1);
      expect(messageColumns['input_mode']?['dflt'], "'text'");
      expect(messageColumns['voice_duration_ms']?['type'], 'INTEGER');
      expect(messageColumns['voice_duration_ms']?['notnull'], 0);

      final audioColumns = await tableInfo('audio_segments');
      expect(audioColumns['audio_kind']?['type'], 'TEXT');
      expect(audioColumns['audio_kind']?['notnull'], 1);
      expect(audioColumns['audio_kind']?['dflt'], "'tts'");
    },
  );

  test('schema v13 creates provider tables', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    expect(db.schemaVersion, 24);
    expect(await db.select(db.llmProfiles).get(), isEmpty);
    expect(await db.select(db.llmActiveProfiles).get(), isEmpty);
  });

  test('provider columns and the active reference match schema v11', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();

    Future<Map<String, Map<String, Object?>>> tableInfo(String table) async {
      final rows = await db.customSelect('PRAGMA table_info($table)').get();
      return {
        for (final row in rows)
          row.read<String>('name'): {
            'type': row.read<String>('type'),
            'notnull': row.read<int>('notnull'),
            'dflt': row.read<String?>('dflt_value'),
          },
      };
    }

    final profileColumns = await tableInfo('llm_profiles');
    expect(profileColumns['max_output_tokens']?['type'], 'INTEGER');
    expect(profileColumns['max_output_tokens']?['notnull'], 1);
    expect(profileColumns['max_output_tokens']?['dflt'], '4096');
    expect(profileColumns['extra_headers_json']?['type'], 'TEXT');
    expect(profileColumns['extra_headers_json']?['dflt'], "'{}'");
    expect(profileColumns['extra_query_json']?['dflt'], "'{}'");
    for (final column in const [
      'auth_header_name',
      'auth_value_template',
      'anthropic_version',
    ]) {
      expect(profileColumns[column]?['notnull'], 0, reason: column);
    }

    final activeColumns = await tableInfo('llm_active_profiles');
    expect(activeColumns['space_id']?['notnull'], 1);
    expect(activeColumns['profile_id']?['notnull'], 0);

    final references = await db
        .customSelect('PRAGMA foreign_key_list(llm_active_profiles)')
        .get();
    expect(references.single.read<String>('table'), 'llm_profiles');
    expect(references.single.read<String>('to'), 'id');
    expect(references.single.read<String>('on_delete'), 'SET NULL');
  });

  test('schema v7 to v9 upgrade preserves rows and applies defaults', () async {
    final db = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (database) {
          database.execute('''
            CREATE TABLE chat_sessions (
              id TEXT NOT NULL PRIMARY KEY,
              space_id TEXT NOT NULL,
              title TEXT NOT NULL,
              mode TEXT NOT NULL,
              language_code TEXT NULL,
              language_name TEXT NULL,
              level TEXT NULL,
              domain_code TEXT NULL,
              domain_name TEXT NULL,
              topic TEXT NULL,
              voice_snapshot_json TEXT NOT NULL,
              snapshot_voice_asset_id TEXT NULL,
              auto_play INTEGER NOT NULL,
              status TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
          database.execute('''
            CREATE TABLE chat_messages (
              id TEXT NOT NULL PRIMARY KEY,
              session_id TEXT NOT NULL REFERENCES chat_sessions (id) ON DELETE CASCADE,
              space_id TEXT NOT NULL,
              seq INTEGER NOT NULL,
              role TEXT NOT NULL,
              text TEXT NOT NULL,
              status TEXT NOT NULL,
              error_code TEXT NULL,
              error_message TEXT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              UNIQUE (session_id, seq)
            )
          ''');
          database.execute('''
            CREATE TABLE audio_segments (
              id TEXT NOT NULL PRIMARY KEY,
              session_id TEXT NOT NULL REFERENCES chat_sessions (id) ON DELETE CASCADE,
              message_id TEXT NOT NULL REFERENCES chat_messages (id) ON DELETE CASCADE,
              space_id TEXT NOT NULL,
              seq INTEGER NOT NULL,
              text TEXT NOT NULL,
              status TEXT NOT NULL,
              relative_path TEXT NULL,
              mime_type TEXT NULL,
              error_code TEXT NULL,
              error_message TEXT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              UNIQUE (message_id, seq)
            )
          ''');
          database.execute('''
            INSERT INTO chat_sessions (
              id, space_id, title, mode, language_code, language_name, level,
              domain_code, domain_name, topic, voice_snapshot_json,
              snapshot_voice_asset_id, auto_play, status, created_at, updated_at
            ) VALUES (
              's1', 'guest', 'Travel', 'structured', 'en', 'English', 'A2',
              'travel', 'Travel', 'Coffee', '{}', NULL, 1, 'active', 1, 1
            )
          ''');
          database.execute('''
            INSERT INTO chat_messages (
              id, session_id, space_id, seq, role, text, status,
              error_code, error_message, created_at, updated_at
            ) VALUES (
              'm1', 's1', 'guest', 1, 'user', 'Hello', 'complete',
              NULL, NULL, 1, 1
            )
          ''');
          database.execute('''
            INSERT INTO audio_segments (
              id, session_id, message_id, space_id, seq, text, status,
              relative_path, mime_type, error_code, error_message,
              created_at, updated_at
            ) VALUES (
              'a1', 's1', 'm1', 'guest', 1, 'Hello', 'ready',
              'audio/a1.mp3', 'audio/mpeg', NULL, NULL, 1, 1
            )
          ''');
          database.execute('PRAGMA user_version = 7');
        },
      ),
    );
    addTearDown(db.close);

    final sessions = await db.select(db.chatSessions).get();
    expect(sessions, hasLength(1));
    expect(sessions.single.id, 's1');
    expect(sessions.single.title, 'Travel');
    expect(sessions.single.conversationNumber, isNull);
    expect(sessions.single.sceneJson, isNull);
    expect(sessions.single.sceneConfirmedAt, isNull);
    expect(sessions.single.sceneOpeningMessageId, isNull);

    final messages = await db.select(db.chatMessages).get();
    expect(messages, hasLength(1));
    expect(messages.single.id, 'm1');
    expect(messages.single.textValue, 'Hello');
    expect(messages.single.inputMode, 'text');
    expect(messages.single.voiceDurationMs, isNull);

    final audioSegments = await db.select(db.audioSegments).get();
    expect(audioSegments, hasLength(1));
    expect(audioSegments.single.id, 'a1');
    expect(audioSegments.single.audioKind, 'tts');

    // The provider tables are created by the upgrade itself, not only by a
    // fresh install, and they start empty so no profile is invented for an
    // existing user.
    expect(db.schemaVersion, 24);
    expect(await db.select(db.llmProfiles).get(), isEmpty);
    expect(await db.select(db.llmActiveProfiles).get(), isEmpty);
  });

  test('schema v1 upgrade preserves sync state and creates indexes', () async {
    final db = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (database) {
          database.execute('''
            CREATE TABLE sync_state (
              key TEXT NOT NULL PRIMARY KEY,
              value TEXT,
              updated_at INTEGER NOT NULL
            )
          ''');
          database.execute(
            "INSERT INTO sync_state (key, value, updated_at) "
            "VALUES ('sync-key', 'sync-value', 1)",
          );
          database.execute('PRAGMA user_version = 1');
        },
      ),
    );
    addTearDown(db.close);

    final syncRows = {
      for (final row in await db.select(db.syncState).get()) row.key: row.value,
    };
    expect(syncRows['sync-key'], 'sync-value');

    final indexes = await db
        .customSelect("SELECT name FROM sqlite_master WHERE type='index'")
        .get();
    final indexNames = indexes.map((row) => row.read<String>('name')).toSet();
    expect(indexNames, contains('voice_profiles_space_updated'));
    expect(indexNames, contains('chat_sessions_space_updated'));
    expect(indexNames, contains('chat_messages_session_seq'));
    expect(indexNames, contains('audio_segments_message_seq'));

    expect(await db.select(db.chatSessions).get(), isEmpty);
    expect(await db.select(db.chatMessages).get(), isEmpty);
    expect(await db.select(db.audioSegments).get(), isEmpty);
    expect(await db.select(db.contextSummaries).get(), isEmpty);
    expect(await db.select(db.voicePresetSettings).get(), isEmpty);
  });

  test(
    'schema v3 upgrade creates preset settings and adds style fields',
    () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (database) {
            database.execute('''
            CREATE TABLE context_summaries (
              id TEXT NOT NULL PRIMARY KEY,
              space_id TEXT NOT NULL,
              session_id TEXT NOT NULL,
              through_seq INTEGER NOT NULL,
              summary TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
            database.execute(
              "INSERT INTO context_summaries (id, space_id, session_id, through_seq, summary, created_at, updated_at) VALUES ('s1', 'guest', 'session-1', 2, '摘要', 1, 1)",
            );
            database.execute(_oldVoiceProfilesSql);
            database.execute('''
            INSERT INTO voice_profiles (
              id, space_id, name, source_kind, preset_voice_id, design_prompt,
              sample_asset_id, playback_rate, emotion, accent,
              custom_instruction, created_at, updated_at
            ) VALUES (
              'p1', 'guest', '旧音色', 'design', NULL, '清晰',
              NULL, 1.0, '温柔', '', '', 1, 1
            )
          ''');
            database.execute('PRAGMA user_version = 3');
          },
        ),
      );
      addTearDown(db.close);

      // The upgrade adds the new table and style columns without losing rows.
      expect(await db.select(db.voicePresetSettings).get(), isEmpty);
      final summaries = await db.select(db.contextSummaries).get();
      expect(summaries.single.id, 's1');
      expect(summaries.single.summary, '摘要');
      final profile = (await db.select(db.voiceProfiles).get()).single;
      expect(profile.name, '旧音色');
      expect(profile.pace, 'natural');
      expect(profile.role, isEmpty);
    },
  );

  test(
    'schema v4 upgrade preserves styles and defaults new MiMo fields',
    () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (database) {
            database.execute(_oldVoiceProfilesSql);
            database.execute(_oldVoicePresetSettingsSql);
            database.execute('''
            INSERT INTO voice_profiles (
              id, space_id, name, source_kind, preset_voice_id, design_prompt,
              sample_asset_id, playback_rate, emotion, accent,
              custom_instruction, created_at, updated_at
            ) VALUES (
              'p1', 'guest', '旧音色', 'design', NULL, '清晰',
              NULL, 1.0, '温柔', '', '', 1, 1
            )
          ''');
            database.execute('''
            INSERT INTO voice_preset_settings (
              space_id, preset_voice_id, playback_rate, emotion, accent,
              custom_instruction, updated_at
            ) VALUES ('guest', 'Mia', 1.0, '活泼', '', '', 1)
          ''');
            database.execute('PRAGMA user_version = 4');
          },
        ),
      );
      addTearDown(db.close);

      final profile = (await db.select(db.voiceProfiles).get()).single;
      expect(profile.emotion, '温柔');
      expect(profile.pace, 'natural');
      expect(profile.role, isEmpty);

      final preset = (await db.select(db.voicePresetSettings).get()).single;
      expect(preset.emotion, '活泼');
      expect(preset.pace, 'natural');
      expect(preset.role, isEmpty);
    },
  );

  test('schema v24 creates fish voices with uniqueness and index', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();

    expect(db.schemaVersion, 24);
    final columns = await db
        .customSelect('PRAGMA table_info(fish_voices)')
        .get();
    expect(
      columns.map((row) => row.read<String>('name')),
      containsAll([
        'id',
        'space_id',
        'name',
        'reference_id',
        'created_at',
        'updated_at',
      ]),
    );

    Future<void> insertVoice(String id, String spaceId, String referenceId) {
      return db
          .into(db.fishVoices)
          .insert(
            FishVoicesCompanion.insert(
              id: id,
              spaceId: spaceId,
              name: '声音 $id',
              referenceId: referenceId,
              createdAt: DateTime.utc(2026, 12, 5),
              updatedAt: DateTime.utc(2026, 12, 5),
            ),
          );
    }

    await insertVoice('v1', 'guest', 'ref-a');
    // The same reference ID is unique per space.
    await expectLater(insertVoice('v2', 'guest', 'ref-a'), throwsA(anything));
    // The same reference ID is allowed in another space.
    await insertVoice('v3', 'user:7', 'ref-a');

    final indexes = await db
        .customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'index' "
          "AND name = 'fish_voices_space_updated'",
        )
        .get();
    expect(indexes, isNotEmpty);
  });
}

