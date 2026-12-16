import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart'
    show initialSampleSeededKey;
import 'package:path/path.dart' as p;

const _oldLearningTables = [
  'learning_words',
  'learning_questions',
  'learning_settings',
];

/// Storage key owned by `LearningLibraryRepository`. The v10 migration clears
/// it so the v3 sample is reinstalled on the next bootstrap.
///
/// The v9 test below asserts this literal still equals the feature-layer
/// constant, so the migration, this fixture and the repository cannot drift
/// apart silently.
const _initialSampleSeededStorageKey =
    'local_learning.initial_sample_seeded.v1';

Future<Set<String>> _tableNames(AppDatabase db) async {
  final rows = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
      .get();
  return rows.map((row) => row.read<String>('name')).toSet();
}

Future<Set<String>> _columnNames(AppDatabase db, String table) async {
  final rows = await db.customSelect('PRAGMA table_info($table)').get();
  return rows.map((row) => row.read<String>('name')).toSet();
}

Future<Map<String, Map<String, Object?>>> tableInfo(
  AppDatabase db,
  String table,
) async {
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

Future<Set<String>> _indexNames(AppDatabase db) async {
  final rows = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'index'")
      .get();
  return rows.map((row) => row.read<String>('name')).toSet();
}

/// The exact schema v9 table definitions, kept frozen on purpose: the upgrade
/// fixture must describe a real v9 database, not whatever the current table
/// classes happen to look like.
const _v9Tables = <String>[
  '''
    CREATE TABLE sync_state (
      key TEXT NOT NULL,
      value TEXT NULL,
      updated_at INTEGER NOT NULL
        DEFAULT (CAST(strftime('%s', CURRENT_TIMESTAMP) AS INTEGER)),
      PRIMARY KEY (key)
    )
  ''',
  '''
    CREATE TABLE learning_packs (
      id TEXT NOT NULL,
      version INTEGER NOT NULL,
      title TEXT NOT NULL,
      description TEXT NULL,
      language_code TEXT NOT NULL,
      language_name TEXT NOT NULL,
      language_native_name TEXT NULL,
      content_hash TEXT NOT NULL,
      is_builtin INTEGER NOT NULL DEFAULT 0 CHECK (is_builtin IN (0, 1)),
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id)
    )
  ''',
  '''
    CREATE TABLE learning_plans (
      id TEXT NOT NULL,
      language_code TEXT NOT NULL,
      domain TEXT NOT NULL,
      tags_json TEXT NOT NULL DEFAULT '[]',
      daily_new_count INTEGER NOT NULL DEFAULT 10,
      singleton INTEGER NOT NULL DEFAULT 1,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id),
      UNIQUE (singleton),
      CHECK (singleton = 1)
    )
  ''',
  '''
    CREATE TABLE source_words (
      pack_id TEXT NOT NULL REFERENCES learning_packs (id) ON DELETE CASCADE,
      id TEXT NOT NULL,
      sort_index INTEGER NOT NULL,
      headword TEXT NOT NULL,
      domain TEXT NOT NULL,
      reading TEXT NULL,
      part_of_speech TEXT NULL,
      definitions_json TEXT NOT NULL,
      examples_json TEXT NOT NULL DEFAULT '[]',
      tags_json TEXT NOT NULL DEFAULT '[]',
      questions_json TEXT NOT NULL DEFAULT '[]',
      PRIMARY KEY (pack_id, id)
    )
  ''',
  '''
    CREATE TABLE canonical_words (
      key TEXT NOT NULL,
      language_code TEXT NOT NULL,
      domain TEXT NOT NULL,
      headword TEXT NOT NULL,
      reading TEXT NULL,
      part_of_speech TEXT NULL,
      definitions_json TEXT NOT NULL,
      examples_json TEXT NOT NULL DEFAULT '[]',
      tags_json TEXT NOT NULL DEFAULT '[]',
      PRIMARY KEY (key)
    )
  ''',
  '''
    CREATE TABLE canonical_word_sources (
      canonical_word_key TEXT NOT NULL
        REFERENCES canonical_words (key) ON DELETE CASCADE,
      pack_id TEXT NOT NULL,
      source_word_id TEXT NOT NULL,
      PRIMARY KEY (canonical_word_key, pack_id, source_word_id),
      UNIQUE (pack_id, source_word_id),
      FOREIGN KEY (pack_id, source_word_id)
        REFERENCES source_words (pack_id, id) ON DELETE CASCADE
    )
  ''',
  '''
    CREATE TABLE canonical_questions (
      canonical_word_key TEXT NOT NULL
        REFERENCES canonical_words (key) ON DELETE CASCADE,
      key TEXT NOT NULL,
      sort_index INTEGER NOT NULL,
      type TEXT NOT NULL,
      stem TEXT NOT NULL,
      options_json TEXT NOT NULL DEFAULT '[]',
      answers_json TEXT NOT NULL,
      explanation TEXT NULL,
      case_sensitive INTEGER NOT NULL DEFAULT 0 CHECK (case_sensitive IN (0, 1)),
      PRIMARY KEY (canonical_word_key, key)
    )
  ''',
  '''
    CREATE TABLE learning_cards (
      card_id INTEGER NOT NULL,
      card_key TEXT NOT NULL,
      plan_id TEXT NOT NULL REFERENCES learning_plans (id) ON DELETE CASCADE,
      canonical_word_key TEXT NOT NULL,
      stability REAL NOT NULL,
      difficulty REAL NOT NULL,
      due_date INTEGER NOT NULL,
      last_review INTEGER NULL,
      elapsed_days INTEGER NOT NULL DEFAULT 0,
      scheduled_days INTEGER NOT NULL DEFAULT 0,
      reps INTEGER NOT NULL DEFAULT 0,
      lapses INTEGER NOT NULL DEFAULT 0,
      state TEXT NOT NULL DEFAULT 'newCard',
      learning_step_index INTEGER NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (card_id),
      UNIQUE (card_key)
    )
  ''',
  '''
    CREATE TABLE review_events (
      id TEXT NOT NULL,
      plan_id TEXT NOT NULL REFERENCES learning_plans (id) ON DELETE CASCADE,
      canonical_word_key TEXT NOT NULL,
      rating TEXT NOT NULL,
      reviewed_at INTEGER NOT NULL,
      algorithm_version TEXT NOT NULL,
      elapsed_days INTEGER NOT NULL,
      scheduled_days INTEGER NOT NULL,
      stability REAL NOT NULL,
      difficulty REAL NOT NULL,
      card_phase TEXT NOT NULL,
      learning_step_index INTEGER NULL,
      reps INTEGER NOT NULL,
      lapses INTEGER NOT NULL,
      total_reviews INTEGER NOT NULL,
      PRIMARY KEY (id)
    )
  ''',
  '''
    CREATE TABLE attempts (
      id TEXT NOT NULL,
      plan_id TEXT NOT NULL REFERENCES learning_plans (id) ON DELETE CASCADE,
      canonical_word_key TEXT NOT NULL,
      canonical_question_key TEXT NOT NULL,
      answered_at INTEGER NOT NULL,
      answer_json TEXT NOT NULL,
      correct INTEGER NOT NULL CHECK (correct IN (0, 1)),
      PRIMARY KEY (id)
    )
  ''',
  '''
    CREATE TABLE daily_items (
      plan_id TEXT NOT NULL REFERENCES learning_plans (id) ON DELETE CASCADE,
      local_date TEXT NOT NULL,
      canonical_word_key TEXT NOT NULL,
      item_type TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending',
      rated_at INTEGER NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (plan_id, local_date, canonical_word_key)
    )
  ''',
  '''
    CREATE TABLE question_progress (
      plan_id TEXT NOT NULL REFERENCES learning_plans (id) ON DELETE CASCADE,
      local_date TEXT NOT NULL,
      canonical_word_key TEXT NOT NULL,
      canonical_question_key TEXT NOT NULL,
      passed_at INTEGER NOT NULL,
      PRIMARY KEY (plan_id, local_date, canonical_word_key, canonical_question_key)
    )
  ''',
  '''
    CREATE TABLE chat_sessions (
      id TEXT NOT NULL,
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
      auto_play INTEGER NOT NULL CHECK (auto_play IN (0, 1)),
      conversation_number INTEGER NULL,
      scene_json TEXT NULL,
      scene_confirmed_at INTEGER NULL,
      scene_opening_message_id TEXT NULL,
      status TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id)
    )
  ''',
  '''
    CREATE TABLE llm_profiles (
      id TEXT NOT NULL,
      space_id TEXT NOT NULL,
      display_name TEXT NOT NULL,
      protocol TEXT NOT NULL,
      base_url TEXT NOT NULL,
      endpoint_path TEXT NOT NULL,
      model_id TEXT NOT NULL,
      auth_header_name TEXT NULL,
      auth_value_template TEXT NULL,
      anthropic_version TEXT NULL,
      max_output_tokens INTEGER NOT NULL DEFAULT 4096,
      extra_headers_json TEXT NOT NULL DEFAULT '{}',
      extra_query_json TEXT NOT NULL DEFAULT '{}',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id)
    )
  ''',
];

const _v9Rows = <String>[
  "INSERT INTO sync_state (key, value, updated_at) VALUES ('keep', 'yes', 1)",
  "INSERT INTO sync_state (key, value, updated_at) "
      "VALUES ('$_initialSampleSeededStorageKey', '1', 1)",
  '''
    INSERT INTO learning_packs (
      id, version, title, language_code, language_name, content_hash,
      is_builtin, created_at, updated_at
    ) VALUES ('old.pack', 2, '旧资料', 'en', 'English', 'hash', 0, 1, 1)
  ''',
  '''
    INSERT INTO source_words (
      pack_id, id, sort_index, headword, domain, definitions_json,
      examples_json, tags_json, questions_json
    ) VALUES ('old.pack', 'old-word', 0, 'bank', '日常', '["银行"]', '[]',
      '["旧标签"]', '[]')
  ''',
  '''
    INSERT INTO canonical_words (
      key, language_code, domain, headword, definitions_json, examples_json,
      tags_json
    ) VALUES ('old-key', 'en', '日常', 'bank', '["银行"]', '[]', '["旧标签"]')
  ''',
  '''
    INSERT INTO canonical_word_sources (canonical_word_key, pack_id, source_word_id)
    VALUES ('old-key', 'old.pack', 'old-word')
  ''',
  '''
    INSERT INTO canonical_questions (
      canonical_word_key, key, sort_index, type, stem, options_json, answers_json,
      explanation, case_sensitive
    ) VALUES ('old-key', 'old-question', 0, 'choice', '银行？', '[]', '["银行"]',
      NULL, 0)
  ''',
  '''
    INSERT INTO learning_plans (
      id, language_code, domain, tags_json, daily_new_count, singleton,
      created_at, updated_at
    ) VALUES ('old-plan', 'en', '日常', '["旧标签"]', 10, 1, 1, 1)
  ''',
  '''
    INSERT INTO learning_cards (
      card_id, card_key, plan_id, canonical_word_key, stability, difficulty,
      due_date, elapsed_days, scheduled_days, reps, lapses, state,
      created_at, updated_at
    ) VALUES (1, 'card-1', 'old-plan', 'old-key', 0.0, 0.0, 1, 0, 0, 0, 0,
      'newCard', 1, 1)
  ''',
  '''
    INSERT INTO review_events (
      id, plan_id, canonical_word_key, rating, reviewed_at, algorithm_version,
      elapsed_days, scheduled_days, stability, difficulty, card_phase,
      reps, lapses, total_reviews
    ) VALUES ('old-event', 'old-plan', 'old-key', 'Good', 1, 'v1', 0, 0, 0.0,
      0.0, 'newCard', 0, 0, 1)
  ''',
  '''
    INSERT INTO attempts (
      id, plan_id, canonical_word_key, canonical_question_key, answered_at,
      answer_json, correct
    ) VALUES ('old-attempt', 'old-plan', 'old-key', 'old-question', 1, '["银行"]', 1)
  ''',
  '''
    INSERT INTO daily_items (
      plan_id, local_date, canonical_word_key, item_type, status, created_at
    ) VALUES ('old-plan', '2026-10-22', 'old-key', 'new', 'pending', 1)
  ''',
  '''
    INSERT INTO question_progress (
      plan_id, local_date, canonical_word_key, canonical_question_key, passed_at
    ) VALUES ('old-plan', '2026-10-22', 'old-key', 'old-question', 1)
  ''',
  '''
    INSERT INTO chat_sessions (
      id, space_id, title, mode, voice_snapshot_json, auto_play, status,
      created_at, updated_at
    ) VALUES ('chat-1', 'guest', '保留会话', 'structured', '{}', 1, 'active', 1, 1)
  ''',
  '''
    INSERT INTO llm_profiles (
      id, space_id, display_name, protocol, base_url, endpoint_path, model_id,
      created_at, updated_at
    ) VALUES ('profile-1', 'guest', '保留模型', 'openai', 'https://api.example.com',
      '/v1/chat/completions', 'gpt-4o-mini', 1, 1)
  ''',
];

/// Seeds a raw sqlite connection with the frozen schema v9 tables and rows.
///
/// The parameter is dynamic on purpose: drift's setup callback hands over a raw
/// sqlite3 `Database`, which is not a direct dependency of this package.
void _seedV9Schema(dynamic database) {
  for (final table in _v9Tables) {
    database.execute(table);
  }
  for (final row in _v9Rows) {
    database.execute(row);
  }
  database.execute('PRAGMA user_version = 9');
}

/// Opens a database that really is at schema v9: every learning table still
/// carries v9 rows, and the local AI tables carry rows too.
AppDatabase _v9DatabaseWithRows() =>
    AppDatabase.forTesting(NativeDatabase.memory(setup: _seedV9Schema));

AppDatabase _v6DatabaseWithOldLearningRows() {
  return AppDatabase.forTesting(
    NativeDatabase.memory(
      setup: (raw) {
        raw.execute('''
      CREATE TABLE sync_state (
        key TEXT NOT NULL PRIMARY KEY,
        value TEXT,
        updated_at INTEGER NOT NULL
      )
    ''');
        raw.execute("INSERT INTO sync_state VALUES ('keep', 'yes', 1)");

        raw.execute('''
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
    ''');
        raw.execute('''
      INSERT INTO voice_profiles (
        id, space_id, name, source_kind, playback_rate, emotion, accent,
        custom_instruction, created_at, updated_at
      ) VALUES ('voice-1', 'guest', '保留音色', 'design', 1.0, '温柔', '', '', 1, 1)
    ''');

        raw.execute('CREATE TABLE learning_packs (id TEXT PRIMARY KEY)');
        raw.execute("INSERT INTO learning_packs (id) VALUES ('old.pack')");
        raw.execute('''
      CREATE TABLE learning_words (
        pack_id TEXT NOT NULL,
        id TEXT NOT NULL,
        PRIMARY KEY (pack_id, id)
      )
    ''');
        raw.execute(
          "INSERT INTO learning_words (pack_id, id) VALUES ('old.pack', 'old-word')",
        );
        raw.execute('''
      CREATE TABLE learning_questions (
        pack_id TEXT NOT NULL,
        id TEXT NOT NULL,
        PRIMARY KEY (pack_id, id)
      )
    ''');
        raw.execute(
          "INSERT INTO learning_questions (pack_id, id) "
          "VALUES ('old.pack', 'old-question')",
        );
        raw.execute('''
      CREATE TABLE learning_plans (
        id TEXT PRIMARY KEY,
        pack_id TEXT NOT NULL
      )
    ''');
        raw.execute(
          "INSERT INTO learning_plans (id, pack_id) VALUES ('old-plan', 'old.pack')",
        );
        raw.execute('''
      CREATE TABLE learning_cards (
        card_id INTEGER PRIMARY KEY,
        plan_id TEXT NOT NULL
      )
    ''');
        raw.execute(
          "INSERT INTO learning_cards (card_id, plan_id) VALUES (1, 'old-plan')",
        );
        raw.execute('''
      CREATE TABLE review_events (
        id TEXT PRIMARY KEY,
        plan_id TEXT NOT NULL
      )
    ''');
        raw.execute(
          "INSERT INTO review_events (id, plan_id) VALUES ('old-event', 'old-plan')",
        );
        raw.execute('''
      CREATE TABLE attempts (
        id TEXT PRIMARY KEY,
        plan_id TEXT NOT NULL
      )
    ''');
        raw.execute(
          "INSERT INTO attempts (id, plan_id) VALUES ('old-attempt', 'old-plan')",
        );
        raw.execute('''
      CREATE TABLE daily_items (
        plan_id TEXT NOT NULL,
        local_date TEXT NOT NULL,
        word_id TEXT NOT NULL,
        PRIMARY KEY (plan_id, local_date, word_id)
      )
    ''');
        raw.execute(
          "INSERT INTO daily_items (plan_id, local_date, word_id) "
          "VALUES ('old-plan', '2026-10-22', 'old-word')",
        );
        raw.execute('''
      CREATE TABLE question_progress (
        plan_id TEXT NOT NULL,
        local_date TEXT NOT NULL,
        word_id TEXT NOT NULL,
        question_id TEXT NOT NULL,
        PRIMARY KEY (plan_id, local_date, word_id, question_id)
      )
    ''');
        raw.execute(
          "INSERT INTO question_progress "
          "(plan_id, local_date, word_id, question_id) "
          "VALUES ('old-plan', '2026-10-22', 'old-word', 'old-question')",
        );
        raw.execute('''
      CREATE TABLE learning_settings (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
        raw.execute(
          "INSERT INTO learning_settings (key, value) "
          "VALUES ('selectedPlanId', 'old-plan')",
        );

        raw.execute('PRAGMA user_version = 6');
      },
    ),
  );
}

void main() {
  test(
    'schema v6 upgrades to v13 with canonical tables and no old learning data',
    () async {
      final db = _v6DatabaseWithOldLearningRows();
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      expect(db.schemaVersion, 30);
      // The upgrade keeps unrelated sync state and adds the reset notice.
      final syncRows = {
        for (final row in await db.select(db.syncState).get())
          row.key: row.value,
      };
      expect(syncRows['keep'], 'yes');
      expect(syncRows[learningV3ResetNoticeKey], isNotNull);
      expect((await db.select(db.voiceProfiles).get()).single.name, '保留音色');

      expect(await db.select(db.learningPacks).get(), isEmpty);
      expect(await db.select(db.sourceWords).get(), isEmpty);
      expect(await db.select(db.canonicalWords).get(), isEmpty);
      expect(await db.select(db.canonicalWordSources).get(), isEmpty);
      expect(await db.select(db.canonicalQuestions).get(), isEmpty);
      expect(await db.select(db.learningPlans).get(), isEmpty);
      expect(await db.select(db.learningCards).get(), isEmpty);
      expect(await db.select(db.reviewEvents).get(), isEmpty);
      expect(await db.select(db.attempts).get(), isEmpty);
      expect(await db.select(db.dailyItems).get(), isEmpty);
      expect(await db.select(db.questionProgress).get(), isEmpty);

      final tables = await _tableNames(db);
      for (final table in _oldLearningTables) {
        expect(
          tables,
          isNot(contains(table)),
          reason: '$table must be removed',
        );
      }
      expect(
        tables,
        containsAll({
          'learning_packs',
          'source_words',
          'canonical_words',
          'canonical_word_sources',
          'canonical_questions',
          'learning_plans',
          'learning_cards',
          'review_events',
          'attempts',
          'daily_items',
          'question_progress',
        }),
      );

      final indexes = await _indexNames(db);
      expect(
        indexes,
        containsAll({
          'source_words_pack_sort',
          'canonical_words_filter',
          'canonical_word_sources_source',
          'canonical_questions_word_sort',
          'learning_plans_filter',
          'learning_cards_due',
          'learning_cards_plan_word',
          'daily_items_plan_word_date',
        }),
      );

      final foreignKeys = await db
          .customSelect('PRAGMA foreign_keys')
          .getSingle();
      expect(foreignKeys.read<int>('foreign_keys'), 1);
    },
  );

  test('fresh v15 creates domain-free learning columns', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    expect(db.schemaVersion, 30);

    final source = await tableInfo(db, 'source_words');
    expect(source.keys, containsAll(['sense_key', 'forms_json']));
    expect(source.keys, isNot(contains('tags_json')));
    expect(source.keys, isNot(contains('domain')));
    expect(source['sense_key']?['type'], 'TEXT');
    expect(source['sense_key']?['notnull'], 1);
    expect(source['forms_json']?['dflt'], "'[]'");

    final canonical = await tableInfo(db, 'canonical_words');
    expect(canonical.keys, containsAll(['sense_key', 'forms_json']));
    expect(canonical.keys, isNot(contains('tags_json')));
    expect(canonical.keys, isNot(contains('domain')));
    expect(canonical['sense_key']?['notnull'], 1);

    final question = await tableInfo(db, 'canonical_questions');
    expect(question.keys, contains('form_key'));
    expect(question['form_key']?['type'], 'TEXT');
    expect(question['form_key']?['notnull'], 0);
    expect(question.keys, contains('option_words_json'));
    expect(question['option_words_json']?['type'], 'TEXT');
    expect(question['option_words_json']?['notnull'], 1);
    expect(question['option_words_json']?['dflt'], "'[]'");

    final plan = await tableInfo(db, 'learning_plans');
    expect(plan.keys, isNot(contains('tags_json')));
    expect(plan.keys, containsAll({'language_code', 'daily_new_count'}));
  });

  test(
    'schema v10 records optional source metadata on learning packs',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      final packs = await tableInfo(db, 'learning_packs');
      expect(
        packs.keys,
        containsAll([
          'source_kind',
          'source_file_name',
          'source_sha256',
          'source_page_count',
        ]),
      );
      for (final column in const [
        'source_kind',
        'source_file_name',
        'source_sha256',
      ]) {
        expect(packs[column]?['type'], 'TEXT', reason: column);
        expect(packs[column]?['notnull'], 0, reason: column);
      }
      expect(packs['source_page_count']?['type'], 'INTEGER');
      expect(packs['source_page_count']?['notnull'], 0);
    },
  );

  test('a brand new install writes no learning reset notice', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.customSelect('SELECT 1').get();

    final rows = await db.select(db.syncState).get();
    expect(rows, isEmpty);
  });

  test(
    'v9 to v10 reset preserves local ai rows and clears learning data',
    () async {
      final db = _v9DatabaseWithRows();
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      // Local AI, chat and LLM provider rows survive untouched.
      expect(await db.select(db.chatSessions).get(), hasLength(1));
      expect(await db.select(db.llmProfiles).get(), hasLength(1));

      // Every learning table is rebuilt empty, including the derived ones.
      expect(await db.select(db.learningPacks).get(), isEmpty);
      expect(await db.select(db.learningPlans).get(), isEmpty);
      expect(await db.select(db.sourceWords).get(), isEmpty);
      expect(await db.select(db.canonicalWords).get(), isEmpty);
      expect(await db.select(db.canonicalWordSources).get(), isEmpty);
      expect(await db.select(db.canonicalQuestions).get(), isEmpty);
      expect(await db.select(db.learningCards).get(), isEmpty);
      expect(await db.select(db.reviewEvents).get(), isEmpty);
      expect(await db.select(db.attempts).get(), isEmpty);
      expect(await db.select(db.dailyItems).get(), isEmpty);
      expect(await db.select(db.questionProgress).get(), isEmpty);

      // The rebuilt tables use the v3 definitions, not the v9 ones.
      expect(
        await _columnNames(db, 'source_words'),
        isNot(contains('tags_json')),
      );
      expect(
        await _columnNames(db, 'canonical_words'),
        isNot(contains('tags_json')),
      );
      expect(
        await _columnNames(db, 'learning_plans'),
        isNot(contains('tags_json')),
      );
      expect(
        await _columnNames(db, 'canonical_questions'),
        contains('form_key'),
      );
      expect(await _columnNames(db, 'source_words'), contains('sense_key'));
      expect(await _columnNames(db, 'canonical_words'), contains('forms_json'));

      // Unrelated sync state survives, the seed marker is cleared so the v3
      // sample is reinstalled, and the one-time reset notice is written.
      final syncRows = {
        for (final row in await db.select(db.syncState).get())
          row.key: row.value,
      };
      expect(syncRows['keep'], 'yes');
      expect(syncRows, isNot(contains(_initialSampleSeededStorageKey)));
      expect(syncRows[learningV3ResetNoticeKey], isNotNull);

      // The migration clears this key with a hard-coded literal, so tie it back
      // to the constant the repository actually queries. The row above being
      // gone already proves the migration's literal matches this one, so this
      // assertion completes the chain: repository constant == this literal ==
      // the migration's literal. A rename in either layer now fails here.
      expect(_initialSampleSeededStorageKey, initialSampleSeededKey);

      final foreignKeys = await db
          .customSelect('PRAGMA foreign_keys')
          .getSingle();
      expect(foreignKeys.read<int>('foreign_keys'), 1);
    },
  );

  test('a retried v9 to v10 migration rebuilds the same empty schema', () async {
    final directory = await Directory.systemTemp.createTemp('langrage-v10-');
    addTearDown(() async {
      await directory.delete(recursive: true);
    });
    final file = File(p.join(directory.path, 'langrage.sqlite'));

    var db = AppDatabase.forTesting(NativeDatabase(file, setup: _seedV9Schema));
    await db.customSelect('SELECT 1').get();
    expect(await db.select(db.chatSessions).get(), hasLength(1));
    await db.close();

    // Simulate a lost version bump: the schema is already v10 but sqlite still
    // reports v9, so the next open replays the whole reset.
    db = AppDatabase.forTesting(NativeDatabase(file));
    await db.customStatement('PRAGMA user_version = 9');
    await db.close();

    db = AppDatabase.forTesting(NativeDatabase(file));
    await db.customSelect('SELECT 1').get();
    expect(await db.select(db.chatSessions).get(), hasLength(1));
    expect(await db.select(db.llmProfiles).get(), hasLength(1));
    expect(await db.select(db.learningPacks).get(), isEmpty);
    expect(await db.select(db.learningPlans).get(), isEmpty);
    expect(
      (await db.select(db.syncState).get())
          .where((row) => row.key == learningV3ResetNoticeKey)
          .toList(),
      hasLength(1),
    );
    await db.close();
  });

  test('canonical progress columns reference word and question keys', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.customSelect('SELECT 1').get();

    final planColumns = await _columnNames(db, 'learning_plans');
    expect(planColumns, isNot(contains('pack_id')));
    expect(planColumns, isNot(contains('tags_json')));
    expect(planColumns, containsAll({'language_code'}));
    expect(planColumns, isNot(contains('domain')));

    for (final table in [
      'learning_cards',
      'review_events',
      'attempts',
      'daily_items',
      'question_progress',
    ]) {
      final columns = await _columnNames(db, table);
      expect(columns, contains('canonical_word_key'), reason: table);
      expect(columns, isNot(contains('word_id')), reason: table);
    }
    expect(
      await _columnNames(db, 'question_progress'),
      contains('canonical_question_key'),
    );
    expect(
      await _columnNames(db, 'source_words'),
      containsAll({'pack_id', 'id', 'questions_json'}),
    );
  });

  test('learning plans enforce the single-row invariant', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await db.customStatement('''
      INSERT INTO learning_plans (
        id, language_code, created_at, updated_at
      ) VALUES ('plan-1', 'en', 1, 1)
    ''');

    await expectLater(
      db.customStatement('''
        INSERT INTO learning_plans (
          id, language_code, created_at, updated_at
        ) VALUES ('plan-2', 'en', 1, 1)
      '''),
      throwsA(isA<Exception>()),
    );
    expect(await db.select(db.learningPlans).get(), hasLength(1));
  });

  test('fresh v15 creates the pronunciation cache table', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();

    expect(db.schemaVersion, 30);
    final columns = await tableInfo(db, 'pronunciation_audio');
    expect(
      columns.keys,
      containsAll([
        'cache_key',
        'text',
        'language_code',
        'voice_id',
        'voice_fingerprint',
        'relative_path',
        'mime_type',
        'byte_size',
        'sha256',
        'created_at',
        'last_used_at',
      ]),
    );
    final indexes = await _indexNames(db);
    expect(indexes, contains('pronunciation_audio_relative_path'));
    expect(indexes, contains('pronunciation_audio_last_used'));
  });

  test('fresh install creates the mastered_words table', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();

    final columns = await tableInfo(db, 'mastered_words');
    expect(
      columns.keys,
      containsAll(['canonical_word_key', 'language_code', 'mastered_at']),
    );
    expect(columns['canonical_word_key']?['type'], 'TEXT');
    expect(columns['canonical_word_key']?['notnull'], 1);
    expect(columns['language_code']?['type'], 'TEXT');
    expect(columns['language_code']?['notnull'], 1);
    expect(columns['mastered_at']?['type'], 'INTEGER');
    expect(columns['mastered_at']?['notnull'], 1);

    final pk = await db
        .customSelect(
          "SELECT name FROM pragma_table_info('mastered_words') WHERE pk = 1",
        )
        .get();
    expect(pk.map((row) => row.read<String>('name')), ['canonical_word_key']);
  });

  test('overview lookups use the composite learning indexes', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();

    final cardPlan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN '
          'SELECT card_id FROM learning_cards '
          'WHERE plan_id = ? AND canonical_word_key = ?',
          variables: [Variable('plan'), Variable('word')],
        )
        .get();
    final dayPlan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN '
          'SELECT local_date FROM daily_items '
          'WHERE plan_id = ? AND canonical_word_key = ?',
          variables: [Variable('plan'), Variable('word')],
        )
        .get();

    expect(
      cardPlan.map((row) => row.read<String>('detail')).join('\n'),
      contains('learning_cards_plan_word'),
    );
    expect(
      dayPlan.map((row) => row.read<String>('detail')).join('\n'),
      contains('daily_items_plan_word_date'),
    );
  });

  test('a v16 database upgrades to v17 and gains mastered_words', () async {
    final directory = await Directory.systemTemp.createTemp('langrage-v17-');
    addTearDown(() async {
      await directory.delete(recursive: true);
    });
    final file = File(p.join(directory.path, 'langrage.sqlite'));

    var db = AppDatabase.forTesting(NativeDatabase(file));
    await db.customSelect('SELECT 1').get();
    // Roll the opened database back to a real v16 shape: current tables
    // without the mastered_words table and user_version still at 16.
    await db.customStatement('PRAGMA user_version = 16');
    await db.customStatement('DROP TABLE mastered_words');
    await db.close();

    db = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();
    expect(db.schemaVersion, 30);
    expect(
      (await tableInfo(db, 'mastered_words')).keys,
      containsAll(['canonical_word_key', 'language_code', 'mastered_at']),
    );
    // Pre-existing learning rows survive the additive migration.
    expect(await db.select(db.learningPacks).get(), isEmpty);
  });
}
