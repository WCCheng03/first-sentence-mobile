import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:path_provider/path_provider.dart';

import '../../features/local_learning/data/learning_language_repository.dart';
import '../../features/local_learning/data/learning_language_tables.dart';
import '../../features/local_learning/data/learning_reminder_tables.dart';
import '../../features/local_learning/data/local_learning_tables.dart';
import '../../features/local_learning/data/pronunciation_audio_tables.dart';
import '../../features/sentence_practice/data/sentence_practice_tables.dart';
import '../../features/local_ai/domain/space_id.dart';
import '../ai/cloud_engine_config.dart';
import 'cloud_provider_tables.dart';
import 'learning_materials_migration_v14.dart';
import 'llm_provider_tables.dart';
import 'local_ai_tables.dart';
import '../state/app_data_change.dart';

part 'app_database.g.dart';

class SyncState extends Table {
  TextColumn get key => text()();
  TextColumn get value => text().nullable()();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

/// Storage key for the one-time notice that the schema v10 upgrade reset the
/// user's learning data.
///
/// Only the v9 to v10 migration writes it, so a brand-new install never shows
/// a reset notice. Reading it consumes it: the notice is displayed once and the
/// row is then deleted.
const String learningV3ResetNoticeKey = 'learning.v3.resetNotice';

@DriftDatabase(
  tables: [
    SyncState,
    VoiceProfiles,
    ConversationRoles,
    ConversationRoleSettings,
    VoiceSettings,
    TtsSettings,
    FishVoices,
    VoicePresetSettings,
    VoiceAssets,
    ChatSessions,
    ChatMessages,
    LocalAiActivityDays,
    AudioSegments,
    ContextSummaries,
    LearningLanguages,
    LearningPacks,
    SourceWords,
    CanonicalWords,
    CanonicalWordSources,
    CanonicalQuestions,
    LearningPlans,
    LearningPlanMaterials,
    LearningReminderSettings,
    LearningCards,
    ReviewEvents,
    Attempts,
    DailyItems,
    QuestionProgress,
    MasteredWords,
    LlmProfiles,
    LlmActiveProfiles,
    PronunciationAudio,
    SentencePracticeSessions,
    SentencePracticeItems,
    SentencePracticeAttempts,
    VoiceProviderProfiles,
    CloudActiveProviders,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase({AppDataChangeBus? bus})
    : _bus = bus ?? AppDataChangeBus.instance,
      super(_openConnection()) {
    _subscribeToTableUpdates();
  }

  AppDatabase.forTesting(super.executor, {AppDataChangeBus? bus})
    : _bus = bus ?? AppDataChangeBus.instance {
    _subscribeToTableUpdates();
  }

  final AppDataChangeBus _bus;
  StreamSubscription<Set<TableUpdate>>? _updatesSubscription;

  void _subscribeToTableUpdates() {
    _updatesSubscription = tableUpdates().listen((updates) {
      if (_shouldNotifyAppDataChange(updates)) {
        _bus.notify();
      }
    }, onError: (Object _, StackTrace __) {});
  }

  @override
  Future<void> close() async {
    final subscription = _updatesSubscription;
    _updatesSubscription = null;
    await subscription?.cancel();
    await super.close();
  }

  /// Non-learning tables whose rows feed cached app-wide state.
  ///
  /// Learning reads subscribe directly to their scoped table streams, so
  /// learning writes must not publish global app-data revisions.
  ///
  /// Conversation-role tables are included so changing the default role or
  /// editing a role refreshes the long-lived AI home state without a route
  /// rebuild.
  static const Set<String> _appDataContentTables = <String>{
    'conversation_roles',
    'conversation_role_settings',
    'voice_assets',
  };

  static bool _shouldNotifyAppDataChange(Set<TableUpdate> updates) {
    for (final update in updates) {
      if (_appDataContentTables.contains(update.table)) {
        return true;
      }
    }
    return false;
  }

  /// Emits one void event per [tableUpdates] batch that touches any of the
  /// given tables, matched by exact SQL table name.
  Stream<void> tableChanges(Set<String> tableNames) {
    return tableUpdates()
        .where(
          (updates) =>
              updates.any((update) => tableNames.contains(update.table)),
        )
        .map((updates) {});
  }

  @override
  // v30 adds canonical_questions.option_words_json for generated choice labels.
  int get schemaVersion => 30;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      beforeOpen: (details) async {
        await customStatement('PRAGMA foreign_keys = ON');
      },
      onCreate: (m) async {
        await m.createAll();
      },
      onUpgrade: (m, from, to) async {
        if (from < 2) {
          await m.createAll();
          return;
        }
        if (from < 3) {
          await m.createTable(contextSummaries);
        }
        if (from < 4) {
          // This creates the current table definition, including pace/role.
          await m.createTable(voicePresetSettings);
        }
        if (from < 5) {
          await m.addColumn(voiceProfiles, voiceProfiles.pace);
          await m.addColumn(voiceProfiles, voiceProfiles.role);
          if (from >= 4) {
            await m.addColumn(voicePresetSettings, voicePresetSettings.pace);
            await m.addColumn(voicePresetSettings, voicePresetSettings.role);
          }
        }
        if (from < 8) {
          // Structured chat metadata and voice-message columns. All new
          // columns are additive; local AI rows are never dropped or
          // recreated. Every database since schema v2 already has the chat
          // tables, but partial synthetic schemas may miss them; create those
          // at the current definition instead of altering them.
          final tableRows = await customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'table'",
          ).get();
          final tableNames = tableRows
              .map((row) => row.read<String>('name'))
              .toSet();
          if (tableNames.contains('chat_sessions')) {
            await m.addColumn(chatSessions, chatSessions.conversationNumber);
            await m.addColumn(chatSessions, chatSessions.sceneJson);
            await m.addColumn(chatSessions, chatSessions.sceneConfirmedAt);
            await m.addColumn(chatSessions, chatSessions.sceneOpeningMessageId);
          } else {
            await m.createTable(chatSessions);
          }
          if (tableNames.contains('chat_messages')) {
            await m.addColumn(chatMessages, chatMessages.inputMode);
            await m.addColumn(chatMessages, chatMessages.voiceDurationMs);
          } else {
            await m.createTable(chatMessages);
          }
          if (tableNames.contains('audio_segments')) {
            await m.addColumn(audioSegments, audioSegments.audioKind);
          } else {
            await m.createTable(audioSegments);
          }
        }
        if (from < 9) {
          // Text model provider switching. Both tables are new and start
          // empty, so existing rows are untouched.
          await m.createTable(llmProfiles);
          await m.createTable(llmActiveProfiles);
        }
        if (from < 17) {
          // Global mastered-word marks are purely additive; create the table
          // without touching any existing learning data.
          await m.createTable(masteredWords);
        }
        if (from < 7) {
          // Learning data is intentionally incompatible. Drop the retired
          // tables in dependency order and create an empty canonical schema.
          // Local AI tables and their rows are not touched.
          for (final table in const [
            'question_progress',
            'daily_items',
            'attempts',
            'review_events',
            'learning_cards',
            'learning_plans',
            'learning_questions',
            'learning_words',
            'learning_packs',
            'learning_settings',
          ]) {
            await customStatement('DROP TABLE IF EXISTS $table');
          }

          await m.createTable(learningPacks);
          await m.createTable(sourceWords);
          await m.createTable(canonicalWords);
          await m.createTable(canonicalWordSources);
          await m.createTable(canonicalQuestions);
          await m.createTable(learningPlans);
          await m.createTable(learningCards);
          await m.createTable(reviewEvents);
          await m.createTable(attempts);
          await m.createTable(dailyItems);
          await m.createTable(questionProgress);

          await m.createIndex(learningPacksLanguage);
          await m.createIndex(sourceWordsPackSort);
          await m.createIndex(canonicalWordsFilter);
          await m.createIndex(canonicalWordSourcesSource);
          await m.createIndex(canonicalQuestionsWordSort);
          await m.createIndex(learningPlansFilter);
          await m.createIndex(learningCardsDue);
          await m.createIndex(reviewEventsReviewed);
          await m.createIndex(attemptsAnswered);
          await m.createIndex(dailyItemsPlanDate);
          await m.createIndex(questionProgressPlanDate);
        }
        if (from < 10) {
          // Learning data v3 is intentionally incompatible with every earlier
          // schema: senses, word forms and per-question form keys replace the
          // old word-level model and tags are gone. Only the learning tables
          // are affected. Local AI, voice, chat and LLM provider tables keep
          // their rows, and so does every unrelated sync state key.
          //
          // The reset runs in one transaction, so a failed or retried migration
          // either leaves the previous learning data intact or rebuilds the
          // same empty v3 schema again; it can never leave half-dropped tables.
          await transaction(() async {
            // Children first: dropping a parent while rows still reference it
            // would trip foreign keys when they are enabled.
            for (final table in const [
              'question_progress',
              'daily_items',
              'attempts',
              'review_events',
              'learning_cards',
              'learning_plans',
              'canonical_questions',
              'canonical_word_sources',
              'source_words',
              'canonical_words',
              'learning_packs',
              // Retired learning tables from before the canonical schema.
              'learning_questions',
              'learning_words',
              'learning_settings',
            ]) {
              await customStatement('DROP TABLE IF EXISTS $table');
            }

            await m.createTable(learningPacks);
            await m.createTable(sourceWords);
            await m.createTable(canonicalWords);
            await m.createTable(canonicalWordSources);
            await m.createTable(canonicalQuestions);
            await m.createTable(learningPlans);
            await m.createTable(learningCards);
            await m.createTable(reviewEvents);
            await m.createTable(attempts);
            await m.createTable(dailyItems);
            await m.createTable(questionProgress);

            await m.createIndex(learningPacksLanguage);
            await m.createIndex(sourceWordsPackSort);
            await m.createIndex(canonicalWordsFilter);
            await m.createIndex(canonicalWordSourcesSource);
            await m.createIndex(canonicalQuestionsWordSort);
            await m.createIndex(learningPlansFilter);
            await m.createIndex(learningCardsDue);
            await m.createIndex(reviewEventsReviewed);
            await m.createIndex(attemptsAnswered);
            await m.createIndex(dailyItemsPlanDate);
            await m.createIndex(questionProgressPlanDate);

            // Partial schemas from very old upgrades may not have created
            // sync_state yet; this is a no-op when it already exists.
            await m.createTable(syncState);

            // The bundled sample is v3 content, so the seed marker is cleared
            // to make the next bootstrap reinstall it. `INSERT OR IGNORE`
            // keeps the migration retry-safe if the version bump was lost.
            await customStatement(
              "DELETE FROM sync_state WHERE key = "
              "'local_learning.initial_sample_seeded.v1'",
            );
            // The timestamp is written explicitly instead of relying on the
            // column default, and `INSERT OR IGNORE` keeps the migration
            // retry-safe if the version bump was lost after a successful run.
            await into(syncState).insert(
              SyncStateCompanion.custom(
                key: Variable(learningV3ResetNoticeKey),
                value: const Variable('true'),
                updatedAt: currentDateAndTime,
              ),
              mode: InsertMode.insertOrIgnore,
            );
          });
        }
        if (from < 12) {
          // Unified language catalog. The tables start empty and are
          // seeded from the canonical catalog in the same upgrade, so the
          // very first launch after the migration already offers complete
          // selectors.
          await m.createTable(learningLanguages);
          await LearningLanguageRepository(this).seedFromLibrary();
        }
        if (from < 11) {
          // Conversation roles are additive. Legacy voice tables stay in
          // place so older code and data remain readable, while the copy uses
          // existence checks so a retried migration cannot duplicate rows or
          // fail on objects that were already created.
          await transaction(() async {
            final tableRows = await customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'table'",
            ).get();
            final tableNames = tableRows
                .map((row) => row.read<String>('name'))
                .toSet();

            if (!tableNames.contains('conversation_roles')) {
              await m.createTable(conversationRoles);
            }
            if (!tableNames.contains('conversation_role_settings')) {
              await m.createTable(conversationRoleSettings);
            }

            if (tableNames.contains('chat_sessions')) {
              final columnRows = await customSelect(
                'PRAGMA table_info(chat_sessions)',
              ).get();
              final columnNames = columnRows
                  .map((row) => row.read<String>('name'))
                  .toSet();
              if (!columnNames.contains('role_snapshot_json')) {
                await m.addColumn(chatSessions, chatSessions.roleSnapshotJson);
              }
            } else {
              await m.createTable(chatSessions);
            }

            final indexRows = await customSelect(
              "SELECT name FROM sqlite_master WHERE type = 'index' "
              "AND name = 'conversation_roles_space_updated'",
            ).get();
            if (indexRows.isEmpty) {
              await m.createIndex(conversationRolesSpaceUpdated);
            }

            if (tableNames.contains('voice_profiles')) {
              await customStatement('''
                INSERT INTO conversation_roles (
                  id, space_id, name, tagline, template_id, director_prompt,
                  director_fields_json, revision, source_kind, preset_voice_id,
                  design_prompt, sample_asset_id, playback_rate, pace, emotion,
                  accent, role, custom_instruction, created_at, updated_at
                )
                SELECT
                  id, space_id, name, '', 'legacy_voice', '', '{}', 1,
                  source_kind, preset_voice_id, design_prompt, sample_asset_id,
                  playback_rate, pace, emotion, accent, role,
                  custom_instruction, created_at, updated_at
                FROM voice_profiles
                WHERE NOT EXISTS (
                  SELECT 1
                  FROM conversation_roles
                  WHERE conversation_roles.id = voice_profiles.id
                )
              ''');
            }
          });
        }
        if (from < 13) {
          // Add the two-phase learning state without rebuilding or clearing
          // the frozen daily queue. Older migrations above may already have
          // created the current table definition, so only add missing columns.
          final tableRows = await customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type = 'table' AND name = 'daily_items'",
          ).get();
          if (tableRows.isEmpty) {
            // Databases that never reached the learning schema carry no daily
            // queue at all; create the full current definition, which already
            // contains the two-phase columns.
            await m.createTable(dailyItems);
          } else {
            await _addTwoPhaseDailyItemColumns(this, m);
          }
        }
        if (from < 14) {
          await migrateLearningMaterialsV14(this, m);
        }
        if (from < 15) {
          // Older paths may have called createAll() already (for example a
          // v9 database upgrading through v10). Keep the final additive step
          // idempotent so those upgrades do not create duplicate indexes.
          final objectRows = await customSelect(
            "SELECT type, name FROM sqlite_master "
            "WHERE name IN ("
            "'pronunciation_audio', "
            "'pronunciation_audio_relative_path', "
            "'pronunciation_audio_last_used'"
            ")",
          ).get();
          final objects = {
            for (final row in objectRows)
              '${row.read<String>('type')}:${row.read<String>('name')}',
          };
          if (!objects.contains('table:pronunciation_audio')) {
            await m.createTable(pronunciationAudio);
          }
          if (!objects.contains('index:pronunciation_audio_relative_path')) {
            await m.createIndex(pronunciationAudioRelativePath);
          }
          if (!objects.contains('index:pronunciation_audio_last_used')) {
            await m.createIndex(pronunciationAudioLastUsed);
          }
        }
        if (from < 16) {
          // Replay-safe: partial legacy fixtures may not have the table at
          // all, and older paths may have created the current definition
          // through createAll() already.
          final tableRows = await customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type = 'table' AND name = 'chat_messages'",
          ).get();
          if (tableRows.isEmpty) {
            await m.createTable(chatMessages);
          } else {
            final columnRows = await customSelect(
              'PRAGMA table_info(chat_messages)',
            ).get();
            final columnNames = columnRows
                .map((row) => row.read<String>('name'))
                .toSet();
            if (!columnNames.contains('translation')) {
              await m.addColumn(chatMessages, chatMessages.translation);
            }
          }
        }
        if (from < 18) {
          // External-library registration columns are purely additive; NULL
          // keeps every pre-v18 row reading as inline storage. Replay-safe:
          // a previously failed migration may already have added some or all
          // of them, so every column is checked before altering. This block
          // runs after the v7 rebuild so `learning_packs` always exists.
          await _addExternalPackColumns(this, m);
        }
        if (from < 19) {
          // The learning home aggregates cards and completed days by plan and
          // word. These indexes keep large libraries from scanning the full
          // plan history during startup. A partially replayable migration may
          // already have created them, so check before each create.
          final objectRows = await customSelect(
            "SELECT type, name FROM sqlite_master "
            "WHERE name IN ("
            "'learning_cards', "
            "'daily_items', "
            "'learning_cards_plan_word', "
            "'daily_items_plan_word_date'"
            ")",
          ).get();
          final objects = {
            for (final row in objectRows)
              '${row.read<String>('type')}:${row.read<String>('name')}',
          };
          if (objects.contains('table:learning_cards') &&
              !objects.contains('index:learning_cards_plan_word')) {
            await m.createIndex(learningCardsPlanWord);
          }
          if (objects.contains('table:daily_items') &&
              !objects.contains('index:daily_items_plan_word_date')) {
            await m.createIndex(dailyItemsPlanWordDate);
          }
        }
        if (from < 20) {
          final tableRows = await customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name IN ("
            "'learning_reminder_settings', "
            "'local_ai_activity_days'"
            ")",
          ).get();
          final existingTables = {
            for (final row in tableRows) row.read<String>('name'),
          };
          if (!existingTables.contains('learning_reminder_settings')) {
            await m.createTable(learningReminderSettings);
          }
          if (!existingTables.contains('local_ai_activity_days')) {
            await m.createTable(localAiActivityDays);
          }
        }
        if (from < 21) {
          await _addLearningDictationColumn(this, m);
        }
        if (from < 22) {
          await _addFishTtsStorage(this, m);
        }
        if (from < 24) {
          await _addFishVoiceStorage(this, m);
        }
        if (from < 25) {
          await _addSentencePracticeTables(this, m);
        }
        if (from < 26) {
          await _addUnifiedCloudAiStorage(this, m);
        }
        if (from < 27) {
          await _addTtsUsageDefaults(this, m);
        }
        if (from < 30) {
          await _addCanonicalQuestionOptionWordsColumn(this, m);
        }
      },
    );
  }
}

/// The single source of truth for the SQLite database file location.
///
/// Memoized so the running database, the snapshot service, and tests all
/// agree on one file even when the platform plugin is unavailable.
Future<File>? _databaseFileFuture;

Future<File> resolveDatabaseFile() {
  return _databaseFileFuture ??= _resolveDatabaseFile();
}

Future<File> _resolveDatabaseFile() async {
  Directory directory;
  try {
    directory = await getApplicationDocumentsDirectory();
  } on MissingPluginException {
    directory = await Directory.systemTemp.createTemp('langrage-db-');
  }
  return File(p.join(directory.path, 'langrage.sqlite'));
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    final File file = await resolveDatabaseFile();
    return NativeDatabase.createInBackground(file);
  });
}

Future<void> _addExternalPackColumns(AppDatabase db, Migrator m) async {
  // Every column is checked independently: a previously interrupted migration
  // may have persisted some ALTER TABLEs without advancing user_version, so a
  // replay must add exactly the missing ones.
  final columnRows = await db
      .customSelect('PRAGMA table_info(learning_packs)')
      .get();
  final columnNames = columnRows.map((row) => row.read<String>('name')).toSet();
  if (!columnNames.contains('storage_kind')) {
    await m.addColumn(db.learningPacks, db.learningPacks.storageKind);
  }
  if (!columnNames.contains('relative_path')) {
    await m.addColumn(db.learningPacks, db.learningPacks.relativePath);
  }
  if (!columnNames.contains('word_count')) {
    await m.addColumn(db.learningPacks, db.learningPacks.wordCount);
  }
  if (!columnNames.contains('question_count')) {
    await m.addColumn(db.learningPacks, db.learningPacks.questionCount);
  }
}

Future<void> _addTwoPhaseDailyItemColumns(AppDatabase db, Migrator m) async {
  final columnRows = await db
      .customSelect('PRAGMA table_info(daily_items)')
      .get();
  final columnNames = columnRows.map((row) => row.read<String>('name')).toSet();
  if (!columnNames.contains('learning_stage')) {
    await m.addColumn(db.dailyItems, db.dailyItems.learningStage);
  }
  if (!columnNames.contains('learning_correct_count')) {
    await m.addColumn(db.dailyItems, db.dailyItems.learningCorrectCount);
  }
  if (!columnNames.contains('learning_wrong_streak')) {
    await m.addColumn(db.dailyItems, db.dailyItems.learningWrongStreak);
  }
  if (!columnNames.contains('learning_relearn_count')) {
    await m.addColumn(db.dailyItems, db.dailyItems.learningRelearnCount);
  }
  if (!columnNames.contains('review_dictation_question_key')) {
    await m.addColumn(db.dailyItems, db.dailyItems.reviewDictationQuestionKey);
  }
  if (!columnNames.contains('review_other_question_key')) {
    await m.addColumn(db.dailyItems, db.dailyItems.reviewOtherQuestionKey);
  }
  if (!columnNames.contains('review_dictation_passed_at')) {
    await m.addColumn(db.dailyItems, db.dailyItems.reviewDictationPassedAt);
  }
  if (!columnNames.contains('review_other_passed_at')) {
    await m.addColumn(db.dailyItems, db.dailyItems.reviewOtherPassedAt);
  }
  if (!columnNames.contains('review_wrong_count')) {
    await m.addColumn(db.dailyItems, db.dailyItems.reviewWrongCount);
  }
}

Future<void> _addLearningDictationColumn(AppDatabase db, Migrator m) async {
  final tableRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master "
        "WHERE type = 'table' AND name = 'daily_items'",
      )
      .get();
  if (tableRows.isEmpty) {
    return;
  }
  final columnRows = await db
      .customSelect('PRAGMA table_info(daily_items)')
      .get();
  final columnNames = columnRows.map((row) => row.read<String>('name')).toSet();
  if (!columnNames.contains('learning_dictation_passed_at')) {
    await m.addColumn(db.dailyItems, db.dailyItems.learningDictationPassedAt);
  }
}

Future<void> _addCanonicalQuestionOptionWordsColumn(
  AppDatabase db,
  Migrator m,
) async {
  final tableRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name = 'canonical_questions'",
      )
      .get();
  if (tableRows.isEmpty) {
    return;
  }
  final columnRows = await db
      .customSelect('PRAGMA table_info(canonical_questions)')
      .get();
  final names = columnRows.map((row) => row.read<String>('name')).toSet();
  if (!names.contains('option_words_json')) {
    await m.addColumn(
      db.canonicalQuestions,
      db.canonicalQuestions.optionWordsJson,
    );
  }
}

Future<void> _addFishTtsStorage(AppDatabase db, Migrator m) async {
  final tableRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name IN ('chat_sessions', 'tts_settings')",
      )
      .get();
  final tableNames = tableRows.map((row) => row.read<String>('name')).toSet();

  if (!tableNames.contains('tts_settings')) {
    await m.createTable(db.ttsSettings);
  }

  if (!tableNames.contains('chat_sessions')) {
    await m.createTable(db.chatSessions);
    return;
  }

  final columnRows = await db
      .customSelect('PRAGMA table_info(chat_sessions)')
      .get();
  final columnNames = columnRows.map((row) => row.read<String>('name')).toSet();
  if (!columnNames.contains('tts_provider')) {
    await m.addColumn(db.chatSessions, db.chatSessions.ttsProvider);
  }
  if (!columnNames.contains('fish_reference_id')) {
    await m.addColumn(db.chatSessions, db.chatSessions.fishReferenceId);
  }
  if (!columnNames.contains('fish_model')) {
    await m.addColumn(db.chatSessions, db.chatSessions.fishModel);
  }
}

Future<void> _addSentencePracticeTables(AppDatabase db, Migrator m) async {
  final tableRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name IN ("
        "'sentence_practice_sessions', "
        "'sentence_practice_items', "
        "'sentence_practice_attempts'"
        ")",
      )
      .get();
  final tableNames = tableRows.map((row) => row.read<String>('name')).toSet();

  if (!tableNames.contains('sentence_practice_sessions')) {
    await m.createTable(db.sentencePracticeSessions);
  }
  if (!tableNames.contains('sentence_practice_items')) {
    await m.createTable(db.sentencePracticeItems);
  }
  if (!tableNames.contains('sentence_practice_attempts')) {
    await m.createTable(db.sentencePracticeAttempts);
  }

  final indexRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND name IN ("
        "'sentence_practice_sessions_created', "
        "'sentence_practice_items_session_sort', "
        "'sentence_practice_attempts_item_attempt'"
        ")",
      )
      .get();
  final indexNames = indexRows.map((row) => row.read<String>('name')).toSet();

  if (!indexNames.contains('sentence_practice_sessions_created')) {
    await m.createIndex(db.sentencePracticeSessionsCreated);
  }
  if (!indexNames.contains('sentence_practice_items_session_sort')) {
    await m.createIndex(db.sentencePracticeItemsSessionSort);
  }
  if (!indexNames.contains('sentence_practice_attempts_item_attempt')) {
    await m.createIndex(db.sentencePracticeAttemptsItemAttempt);
  }
}

Future<void> _addFishVoiceStorage(AppDatabase db, Migrator m) async {
  final tableRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name IN ('fish_voices', 'tts_settings')",
      )
      .get();
  final tableNames = tableRows.map((row) => row.read<String>('name')).toSet();

  if (!tableNames.contains('fish_voices')) {
    await m.createTable(db.fishVoices);
  }

  final indexRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND name = 'fish_voices_space_updated'",
      )
      .get();
  if (indexRows.isEmpty) {
    await m.createIndex(db.fishVoicesSpaceUpdated);
  }

  if (!tableNames.contains('tts_settings')) {
    return;
  }

  // Seed one named default voice per space from the single legacy
  // Fish reference. Only spaces without any Fish voice yet are seeded,
  // and INSERT OR IGNORE keeps a replayed migration from duplicating rows.
  final legacyRows = await db
      .customSelect(
        "SELECT space_id, fish_reference_id FROM tts_settings "
        "WHERE fish_reference_id IS NOT NULL "
        "AND TRIM(fish_reference_id) != ''",
      )
      .get();
  for (final row in legacyRows) {
    final spaceId = row.read<String>('space_id');
    final referenceId = row.read<String>('fish_reference_id').trim();
    final existingCount = db.fishVoices.id.count();
    final countQuery = db.selectOnly(db.fishVoices)
      ..addColumns([existingCount])
      ..where(db.fishVoices.spaceId.equals(spaceId));
    final seeded = (await countQuery.getSingle()).read(existingCount) ?? 0;
    if (seeded > 0) {
      continue;
    }
    final now = DateTime.now().toUtc();
    await db
        .into(db.fishVoices)
        .insert(
          FishVoicesCompanion.insert(
            id: Uuid().v4(),
            spaceId: spaceId,
            name: '默认 Fish 声音',
            referenceId: referenceId,
            createdAt: now,
            updatedAt: now,
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }
}

Future<void> _addUnifiedCloudAiStorage(AppDatabase db, Migrator m) async {
  final tableRows = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
      .get();
  final tableNames = tableRows.map((row) => row.read<String>('name')).toSet();

  if (!tableNames.contains('voice_provider_profiles')) {
    await m.createTable(db.voiceProviderProfiles);
  }
  if (!tableNames.contains('cloud_active_providers')) {
    await m.createTable(db.cloudActiveProviders);
  }

  final indexRows = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'index' "
        "AND name = 'voice_provider_profiles_space_modality_updated'",
      )
      .get();
  if (indexRows.isEmpty) {
    await m.createIndex(db.voiceProviderProfilesSpaceModalityUpdated);
  }

  Future<Set<String>> columns(String table) async {
    if (!tableNames.contains(table)) {
      return <String>{};
    }
    final rows = await db.customSelect('PRAGMA table_info($table)').get();
    return rows.map((row) => row.read<String>('name')).toSet();
  }

  final llmColumns = await columns('llm_profiles');
  if (llmColumns.isNotEmpty) {
    if (!llmColumns.contains('is_archived')) {
      await m.addColumn(db.llmProfiles, db.llmProfiles.isArchived);
    }
    if (!llmColumns.contains('is_ready')) {
      await m.addColumn(db.llmProfiles, db.llmProfiles.isReady);
    }
  }

  final chatColumns = await columns('chat_sessions');
  if (chatColumns.isNotEmpty) {
    if (!chatColumns.contains('llm_snapshot_json')) {
      await m.addColumn(db.chatSessions, db.chatSessions.llmSnapshotJson);
    }
    if (!chatColumns.contains('llm_config_id')) {
      await m.addColumn(db.chatSessions, db.chatSessions.llmConfigId);
    }
    if (!chatColumns.contains('tts_snapshot_json')) {
      await m.addColumn(db.chatSessions, db.chatSessions.ttsSnapshotJson);
    }
    if (!chatColumns.contains('tts_config_id')) {
      await m.addColumn(db.chatSessions, db.chatSessions.ttsConfigId);
    }
  } else {
    await m.createTable(db.chatSessions);
  }

  final practiceColumns = await columns('sentence_practice_sessions');
  if (practiceColumns.isNotEmpty) {
    if (!practiceColumns.contains('llm_snapshot_json')) {
      await m.addColumn(
        db.sentencePracticeSessions,
        db.sentencePracticeSessions.llmSnapshotJson,
      );
    }
    if (!practiceColumns.contains('llm_config_id')) {
      await m.addColumn(
        db.sentencePracticeSessions,
        db.sentencePracticeSessions.llmConfigId,
      );
    }
  } else {
    await m.createTable(db.sentencePracticeSessions);
  }

  final spaceSelects = <String>[];
  for (final table in const [
    'llm_profiles',
    'llm_active_profiles',
    'chat_sessions',
    'tts_settings',
    'fish_voices',
  ]) {
    if (tableNames.contains(table)) {
      spaceSelects.add('SELECT space_id FROM $table');
    }
  }
  if (spaceSelects.isEmpty) {
    return;
  }
  final spaceRows = await db.customSelect(spaceSelects.join(' UNION ')).get();

  final fishModels = <String, String>{};
  if (tableNames.contains('tts_settings')) {
    final modelRows = await db
        .customSelect(
          "SELECT space_id, fish_model FROM tts_settings "
          "WHERE fish_model IS NOT NULL AND TRIM(fish_model) != ''",
        )
        .get();
    for (final row in modelRows) {
      fishModels[row.read<String>('space_id')] = row
          .read<String>('fish_model')
          .trim();
    }
  }

  final now = DateTime.now().toUtc();
  for (final row in spaceRows) {
    final spaceId = row.read<String>('space_id');
    final space = SpaceId.parse(spaceId);
    final fishModel = fishModels[spaceId] ?? 's3-pro';
    for (final config in <CloudProviderConfig>[
      CloudBuiltInConfigs.mimoAsr(space),
      CloudBuiltInConfigs.mimoTts(space),
      CloudBuiltInConfigs.fishTts(space, modelName: fishModel),
    ]) {
      await db
          .into(db.voiceProviderProfiles)
          .insert(
            _voiceProviderCompanion(config, now),
            mode: InsertMode.insertOrIgnore,
          );
    }

    await db
        .into(db.cloudActiveProviders)
        .insert(
          CloudActiveProvidersCompanion.insert(
            spaceId: spaceId,
            modality: AiModality.asr.name,
            providerId: const Value(CloudBuiltInConfigs.mimoAsrId),
          ),
          mode: InsertMode.insertOrIgnore,
        );
    await db
        .into(db.cloudActiveProviders)
        .insert(
          CloudActiveProvidersCompanion.insert(
            spaceId: spaceId,
            modality: AiModality.tts.name,
            providerId: const Value(null),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  if (tableNames.contains('chat_sessions')) {
    final sessionRows = await db
        .customSelect(
          'SELECT id, space_id, tts_provider, fish_model FROM chat_sessions',
        )
        .get();
    for (final row in sessionRows) {
      final space = SpaceId.parse(row.read<String>('space_id'));
      final provider = row.read<String?>('tts_provider') ?? 'mimo';
      final fishModel = row.read<String?>('fish_model');
      final config = provider == 'fish'
          ? CloudBuiltInConfigs.fishTts(
              space,
              modelName: fishModel == null || fishModel.trim().isEmpty
                  ? 's3-pro'
                  : fishModel.trim(),
            )
          : CloudBuiltInConfigs.mimoTts(space);
      await (db.update(
        db.chatSessions,
      )..where((session) => session.id.equals(row.read<String>('id')))).write(
        ChatSessionsCompanion(
          ttsSnapshotJson: Value(
            jsonEncode(CloudEngineSnapshot.fromConfig(config).toJson()),
          ),
          ttsConfigId: Value(config.id),
        ),
      );
    }
  }
}

Future<void> _addTtsUsageDefaults(AppDatabase db, Migrator m) async {
  final tableRows = await db
      .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
      .get();
  final tableNames = tableRows.map((row) => row.read<String>('name')).toSet();
  if (!tableNames.contains('tts_settings')) {
    return;
  }

  final columnRows = await db
      .customSelect('PRAGMA table_info(tts_settings)')
      .get();
  final columns = columnRows.map((row) => row.read<String>('name')).toSet();
  if (!columns.contains('chat_adapter_type')) {
    await m.addColumn(db.ttsSettings, db.ttsSettings.chatAdapterType);
  }
  if (!columns.contains('pronunciation_adapter_type')) {
    await m.addColumn(db.ttsSettings, db.ttsSettings.pronunciationAdapterType);
  }
  if (!columns.contains('tts_defaults_initialized')) {
    await m.addColumn(db.ttsSettings, db.ttsSettings.ttsDefaultsInitialized);
  }

  final pendingRows = await db
      .customSelect(
        'SELECT space_id, chat_adapter_type, pronunciation_adapter_type '
        'FROM tts_settings '
        'WHERE tts_defaults_initialized = 0',
      )
      .get();
  final canReadLegacy =
      tableNames.contains('cloud_active_providers') &&
      tableNames.contains('voice_provider_profiles');
  for (final row in pendingRows) {
    final spaceId = row.read<String>('space_id');
    String? legacyAdapter;
    if (canReadLegacy) {
      final legacy = await db
          .customSelect(
            '''
              SELECT providers.adapter_type
              FROM cloud_active_providers AS active
              JOIN voice_provider_profiles AS providers
                ON providers.space_id = active.space_id
               AND providers.modality = active.modality
               AND providers.id = active.provider_id
              WHERE active.space_id = ?
                AND active.modality = 'tts'
              LIMIT 1
            ''',
            variables: [Variable.withString(spaceId)],
          )
          .getSingleOrNull();
      final adapter = legacy?.read<String?>('adapter_type')?.trim();
      if (adapter == 'mimo_tts' || adapter == 'fish_tts') {
        legacyAdapter = adapter;
      }
    }
    await (db.update(
      db.ttsSettings,
    )..where((table) => table.spaceId.equals(spaceId))).write(
      TtsSettingsCompanion(
        chatAdapterType: Value(
          _validTtsAdapter(row.read<String?>('chat_adapter_type')) ??
              legacyAdapter,
        ),
        pronunciationAdapterType: Value(
          _validTtsAdapter(row.read<String?>('pronunciation_adapter_type')) ??
              legacyAdapter,
        ),
        ttsDefaultsInitialized: const Value(true),
      ),
    );
  }
}

String? _validTtsAdapter(String? value) {
  final normalized = value?.trim();
  return normalized == 'mimo_tts' || normalized == 'fish_tts'
      ? normalized
      : null;
}

VoiceProviderProfilesCompanion _voiceProviderCompanion(
  CloudProviderConfig config,
  DateTime now,
) {
  return VoiceProviderProfilesCompanion.insert(
    id: config.id,
    spaceId: config.space.value,
    modality: config.modality.name,
    adapterType: config.adapterType.wire,
    displayName: config.displayName,
    baseUrl: config.endpoint.baseUrl,
    endpointPath: config.endpoint.path,
    modelName: config.modelName,
    authMode: Value(config.auth.mode.name),
    authHeaderName: Value(config.auth.headerName),
    authValueTemplate: Value(config.auth.valueTemplate),
    extraParamsJson: Value(jsonEncode(config.extraParams)),
    isArchived: Value(config.isArchived),
    isReady: Value(config.isReady),
    createdAt: now,
    updatedAt: now,
  );
}
