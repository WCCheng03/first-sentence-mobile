import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:path/path.dart' as p;

const _v10VoiceProfilesSql = '''
  CREATE TABLE voice_profiles (
    id TEXT NOT NULL PRIMARY KEY,
    space_id TEXT NOT NULL,
    name TEXT NOT NULL,
    source_kind TEXT NOT NULL,
    preset_voice_id TEXT,
    design_prompt TEXT,
    sample_asset_id TEXT,
    playback_rate REAL NOT NULL,
    pace TEXT NOT NULL DEFAULT 'natural',
    emotion TEXT NOT NULL,
    accent TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT '',
    custom_instruction TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )
''';

const _v10VoiceSettingsSql = '''
  CREATE TABLE voice_settings (
    space_id TEXT NOT NULL PRIMARY KEY,
    enabled_kind TEXT NOT NULL,
    enabled_preset_voice_id TEXT,
    enabled_profile_id TEXT,
    updated_at INTEGER NOT NULL
  )
''';

const _v10VoicePresetSettingsSql = '''
  CREATE TABLE voice_preset_settings (
    space_id TEXT NOT NULL,
    preset_voice_id TEXT NOT NULL,
    playback_rate REAL NOT NULL,
    pace TEXT NOT NULL DEFAULT 'natural',
    emotion TEXT NOT NULL,
    accent TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT '',
    custom_instruction TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (space_id, preset_voice_id)
  )
''';

const _v10VoiceAssetsSql = '''
  CREATE TABLE voice_assets (
    id TEXT NOT NULL PRIMARY KEY,
    space_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    relative_path TEXT NOT NULL,
    mime_type TEXT NOT NULL,
    sha256 TEXT NOT NULL,
    byte_size INTEGER NOT NULL,
    created_at INTEGER NOT NULL
  )
''';

const _v10ChatSessionsSql = '''
  CREATE TABLE chat_sessions (
    id TEXT NOT NULL PRIMARY KEY,
    space_id TEXT NOT NULL,
    title TEXT NOT NULL,
    mode TEXT NOT NULL,
    language_code TEXT,
    language_name TEXT,
    level TEXT,
    domain_code TEXT,
    domain_name TEXT,
    topic TEXT,
    voice_snapshot_json TEXT NOT NULL,
    snapshot_voice_asset_id TEXT,
    auto_play INTEGER NOT NULL,
    conversation_number INTEGER,
    scene_json TEXT,
    scene_confirmed_at INTEGER,
    scene_opening_message_id TEXT,
    status TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL
  )
''';

AppDatabase _openV10(File file) {
  return AppDatabase.forTesting(NativeDatabase(file, setup: _seedV10));
}

void _seedV10(dynamic database) {
  database.execute(_v10VoiceProfilesSql);
  database.execute(_v10VoiceSettingsSql);
  database.execute(_v10VoicePresetSettingsSql);
  database.execute(_v10VoiceAssetsSql);
  database.execute(_v10ChatSessionsSql);
  database.execute('''
    INSERT INTO voice_profiles (
      id, space_id, name, source_kind, preset_voice_id, design_prompt,
      sample_asset_id, playback_rate, pace, emotion, accent, role,
      custom_instruction, created_at, updated_at
    ) VALUES (
      'legacy-profile-1', 'guest', 'Legacy Voice', 'design', NULL,
      'warm and clear', NULL, 1.0, 'natural', 'gentle', '', 'teacher',
      'slow down', 1000, 2000
    )
  ''');
  database.execute('''
    INSERT INTO voice_settings (
      space_id, enabled_kind, enabled_preset_voice_id, enabled_profile_id,
      updated_at
    ) VALUES ('guest', 'custom', NULL, 'legacy-profile-1', 2000)
  ''');
  database.execute('''
    INSERT INTO voice_preset_settings (
      space_id, preset_voice_id, playback_rate, pace, emotion, accent, role,
      custom_instruction, updated_at
    ) VALUES ('guest', 'mimo_default', 1.0, 'natural', '', '', '', '', 2000)
  ''');
  database.execute('''
    INSERT INTO voice_assets (
      id, space_id, kind, relative_path, mime_type, sha256, byte_size,
      created_at
    ) VALUES (
      'legacy-asset-1', 'guest', 'clone', 'clones/legacy.wav', 'audio/wav',
      'legacy-sha256', 10, 1000
    )
  ''');
  database.execute('''
    INSERT INTO chat_sessions (
      id, space_id, title, mode, language_code, language_name, level,
      domain_code, domain_name, topic, voice_snapshot_json,
      snapshot_voice_asset_id, auto_play, conversation_number, scene_json,
      scene_confirmed_at, scene_opening_message_id, status, created_at,
      updated_at
    ) VALUES (
      'legacy-session-1', 'guest', 'Old chat', 'general', NULL, NULL, NULL,
      NULL, NULL, NULL, '{}', NULL, 0, NULL, NULL, NULL, NULL, 'active',
      1000, 2000
    )
  ''');
  database.execute('PRAGMA user_version = 10');
}

void main() {
  late Directory tempDir;
  late File databaseFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('conversation-role-v10-');
    databaseFile = File(p.join(tempDir.path, 'langrage.sqlite'));
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'schema v10 upgrades to the current version and copies legacy voice rows',
    () async {
      final db = _openV10(databaseFile);
      addTearDown(db.close);

      final roleRows = await db.customSelect('''
      SELECT id, name, tagline, template_id, director_prompt,
             director_fields_json, revision, source_kind, preset_voice_id,
             design_prompt, sample_asset_id, playback_rate, pace, emotion,
             accent, role, custom_instruction
      FROM conversation_roles
    ''').get();
      expect(roleRows, hasLength(1));
      final role = roleRows.single;
      expect(role.read<String>('id'), 'legacy-profile-1');
      expect(role.read<String>('name'), 'Legacy Voice');
      expect(role.read<String>('tagline'), isEmpty);
      expect(role.read<String>('template_id'), 'legacy_voice');
      expect(role.read<String>('director_prompt'), isEmpty);
      expect(role.read<String>('director_fields_json'), '{}');
      expect(role.read<int>('revision'), 1);
      expect(role.read<String>('source_kind'), 'design');
      expect(role.read<String?>('preset_voice_id'), isNull);
      expect(role.read<String>('design_prompt'), 'warm and clear');
      expect(role.read<String?>('sample_asset_id'), isNull);
      expect(role.read<double>('playback_rate'), 1.0);
      expect(role.read<String>('pace'), 'natural');
      expect(role.read<String>('emotion'), 'gentle');
      expect(role.read<String>('accent'), isEmpty);
      expect(role.read<String>('role'), 'teacher');
      expect(role.read<String>('custom_instruction'), 'slow down');

      final sessionRows = await db.customSelect('''
      SELECT role_snapshot_json
      FROM chat_sessions
      WHERE id = 'legacy-session-1'
    ''').get();
      expect(sessionRows, hasLength(1));
      expect(sessionRows.single.read<String?>('role_snapshot_json'), isNull);

      expect(await db.select(db.voiceProfiles).get(), hasLength(1));
      expect(await db.select(db.voiceSettings).get(), hasLength(1));
      expect(await db.select(db.voicePresetSettings).get(), hasLength(1));
      expect(await db.select(db.voiceAssets).get(), hasLength(1));
      final settingRows = await db
          .customSelect(
            'SELECT count(*) AS count FROM conversation_role_settings',
          )
          .get();
      expect(settingRows.single.read<int>('count'), 0);

      final indexes = await db.customSelect('''
      SELECT name
      FROM sqlite_master
      WHERE type = 'index' AND name = 'conversation_roles_space_updated'
    ''').get();
      expect(indexes, hasLength(1));

      final version = await db.customSelect('PRAGMA user_version').get();
      expect(version.single.read<int>('user_version'), 25);
    },
  );

  test('schema migration can be replayed without duplicating rows', () async {
    final first = _openV10(databaseFile);
    await first.customSelect('SELECT 1').get();
    await first.close();

    final replay = AppDatabase.forTesting(
      NativeDatabase(
        databaseFile,
        setup: (database) {
          database.execute('PRAGMA user_version = 10');
        },
      ),
    );
    addTearDown(replay.close);

    final roleRows = await replay
        .customSelect('SELECT count(*) AS count FROM conversation_roles')
        .get();
    expect(roleRows.single.read<int>('count'), 1);

    final legacyRows = await replay
        .customSelect('SELECT count(*) AS count FROM voice_profiles')
        .get();
    expect(legacyRows.single.read<int>('count'), 1);

    final sessionRows = await replay.customSelect('''
      SELECT role_snapshot_json
      FROM chat_sessions
      WHERE id = 'legacy-session-1'
    ''').get();
    expect(sessionRows.single.read<String?>('role_snapshot_json'), isNull);

    final version = await replay.customSelect('PRAGMA user_version').get();
    expect(version.single.read<int>('user_version'), 25);
  });
}
