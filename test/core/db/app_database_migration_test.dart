import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
// sqlite3 is already a transitive runtime dependency of drift.
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_row_support.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  test('v28 to v30 preserves data and adds canonical option words', () async {
    final directory = await Directory.systemTemp.createTemp('langrage-v30-');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final file = p.join(directory.path, 'db.sqlite');
    final first = AppDatabase.forTesting(NativeDatabase(File(file)));
    await first
        .into(first.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: 'schema-30-probe',
            value: const Value('preserved'),
            updatedAt: Value(DateTime.utc(2026, 12, 10)),
          ),
        );
    await first.customStatement('PRAGMA user_version = 28');
    await first.close();

    final reopened = AppDatabase.forTesting(NativeDatabase(File(file)));
    addTearDown(reopened.close);
    await reopened.customSelect('SELECT 1').get();

    expect(reopened.schemaVersion, 30);
    expect(
      (await reopened.select(reopened.syncState).getSingle()).value,
      'preserved',
    );
  });

  test(
    'v29 to v30 adds canonical option_words_json once and keeps rows',
    () async {
      final directory = await Directory.systemTemp.createTemp('langrage-v30-');
      addTearDown(() async {
        if (await directory.exists()) await directory.delete(recursive: true);
      });
      final file = p.join(directory.path, 'db.sqlite');
      final raw = sqlite3.open(file);
      raw.execute(
        'CREATE TABLE canonical_questions ('
        'canonical_word_key TEXT NOT NULL, key TEXT NOT NULL, '
        'sort_index INTEGER NOT NULL, type TEXT NOT NULL, form_key TEXT NULL, '
        'stem TEXT NOT NULL, options_json TEXT NOT NULL DEFAULT \'[]\', '
        'answers_json TEXT NOT NULL, explanation TEXT NULL, '
        'case_sensitive INTEGER NOT NULL DEFAULT 0, '
        'PRIMARY KEY (canonical_word_key, key))',
      );
      raw.execute(
        "INSERT INTO canonical_questions "
        "(canonical_word_key, key, sort_index, type, stem, answers_json) "
        "VALUES ('word', 'q', 0, 'dictation', 'stem', '[\"a\"]')",
      );
      raw.execute('PRAGMA user_version = 29');
      raw.close();

      final db = AppDatabase.forTesting(NativeDatabase(File(file)));
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();
      final columns = await db
          .customSelect('PRAGMA table_info(canonical_questions)')
          .get();
      expect(
        columns.map((row) => row.read<String>('name')),
        contains('option_words_json'),
      );
      final row = await db.select(db.canonicalQuestions).getSingle();
      expect(row.stem, 'stem');
      expect(row.optionWordsJson, '[]');
      await db.close();

      final replay = sqlite3.open(file);
      replay.execute('PRAGMA user_version = 29');
      replay.close();
      final reopened = AppDatabase.forTesting(NativeDatabase(File(file)));
      addTearDown(reopened.close);
      await reopened.customSelect('SELECT 1').get();
      expect(reopened.schemaVersion, 30);
      expect(
        await reopened.select(reopened.canonicalQuestions).get(),
        hasLength(1),
      );
    },
  );

  group('v24 to v25 sentence practice migration', () {
    test(
      'v24 migration preserves learning data and creates empty practice tables',
      () async {
        final db = _openV24DatabaseWithDailyItem();
        addTearDown(db.close);

        await db.customSelect('SELECT 1').get();

        expect(db.schemaVersion, 30);
        final dailyItems = await db.select(db.dailyItems).get();
        expect(dailyItems, hasLength(1));
        expect(dailyItems.single.canonicalWordKey, 'preserved-word');
        expect(await db.select(db.sentencePracticeSessions).get(), isEmpty);
        expect(await db.select(db.sentencePracticeItems).get(), isEmpty);
        expect(await db.select(db.sentencePracticeAttempts).get(), isEmpty);
      },
    );

    test('v24 practice migration is replay-safe', () async {
      final directory = await Directory.systemTemp.createTemp('langrage-v25-');
      addTearDown(() async {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });
      final file = p.join(directory.path, 'db.sqlite');
      final raw = sqlite3.open(file);
      for (final statement in [
        ..._v24PracticeMigrationFixture,
        'PRAGMA user_version = 24',
      ]) {
        raw.execute(statement);
      }
      raw.close();

      final first = AppDatabase.forTesting(NativeDatabase(File(file)));
      await first.customSelect('SELECT 1').get();
      expect(await first.select(first.sentencePracticeSessions).get(), isEmpty);
      await first.customStatement('PRAGMA user_version = 24');
      await first.close();

      final retry = AppDatabase.forTesting(NativeDatabase(File(file)));
      addTearDown(retry.close);
      await retry.customSelect('SELECT 1').get();

      expect(retry.schemaVersion, 30);
      expect(await retry.select(retry.dailyItems).get(), hasLength(1));
      expect(await retry.select(retry.sentencePracticeSessions).get(), isEmpty);
      expect(await retry.select(retry.sentencePracticeItems).get(), isEmpty);
      expect(await retry.select(retry.sentencePracticeAttempts).get(), isEmpty);
    });
  });
  group('v25 to v26 unified cloud AI migration', () {
    test(
      'retains original llm and voice data and initializes voice profiles',
      () async {
        final db = AppDatabase.forTesting(
          NativeDatabase.memory(
            setup: (database) {
              for (final statement in [
                ..._v25UnifiedCloudMigrationFixture,
                'PRAGMA user_version = 25',
              ]) {
                database.execute(statement);
              }
            },
          ),
        );
        addTearDown(db.close);

        await db.customSelect('SELECT 1').get();

        expect(db.schemaVersion, 30);
        final llm = await db.select(db.llmProfiles).getSingle();
        expect(llm.id, 'legacy-llm');
        expect(llm.isArchived, isFalse);
        expect(llm.isReady, isTrue);
        expect(
          (await db.select(db.llmActiveProfiles).getSingle()).profileId,
          'legacy-llm',
        );

        final voiceProfiles = await db.select(db.voiceProviderProfiles).get();
        expect(
          voiceProfiles.map((row) => '${row.modality}:${row.id}').toSet(),
          containsAll(<String>{
            'asr:builtin-mimo-asr',
            'tts:builtin-mimo-tts',
            'tts:builtin-fish-tts',
          }),
        );
        final fish = voiceProfiles.singleWhere(
          (row) => row.id == 'builtin-fish-tts',
        );
        expect(fish.modelName, 's1');
        final activeModalities =
            (await db.select(db.cloudActiveProviders).get())
                .map((row) => row.modality)
                .toSet();
        expect(activeModalities, contains('asr'));
        expect(activeModalities, contains('tts'));

        final chat = await db.select(db.chatSessions).getSingle();
        expect(chat.llmSnapshotJson, isNull);
        expect(chat.ttsSnapshotJson, isNotNull);
        expect(chat.ttsConfigId, 'builtin-fish-tts');
        final practice = await db
            .select(db.sentencePracticeSessions)
            .getSingle();
        expect(practice.llmSnapshotJson, isNull);
      },
    );
  });
  group('v13 to v14 learning migration', () {
    test('mixed-domain candidates leave the plan unselected', () async {
      final db = _openV13(
        seed: [
          ..._language('en', 'English'),
          ..._pack('pure.business', 'en', 'Business'),
          ..._source(
            packId: 'pure.business',
            id: 'pure-meeting',
            headword: 'meeting',
            domain: '商务',
            senseKey: 'sense-1',
          ),
          ..._pack('mixed.scope', 'en', 'Mixed'),
          ..._source(
            packId: 'mixed.scope',
            id: 'mixed-meeting',
            headword: 'meeting',
            domain: '商务',
            senseKey: 'sense-1',
          ),
          ..._source(
            packId: 'mixed.scope',
            id: 'mixed-trip',
            headword: 'trip',
            domain: '旅行',
            senseKey: 'sense-1',
          ),
          ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
        ],
      );
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      expect(db.schemaVersion, 30);
      expect(await db.select(db.learningPlanMaterials).get(), isEmpty);
      expect(
        await db
            .customSelect(
              "SELECT name FROM sqlite_master WHERE name = 'learning_domains'",
            )
            .get(),
        isEmpty,
      );
      final plan = await LearningLibraryRepository(db).currentPlan();
      expect(plan, isNotNull);
      expect(plan!.materialIds, isEmpty);
    });

    test('empty source domains make a candidate impure', () async {
      final db = _openV13(
        seed: [
          ..._language('en', 'English'),
          ..._pack('empty.scope', 'en', 'Empty scope'),
          ..._source(
            packId: 'empty.scope',
            id: 'matching-word',
            headword: 'meeting',
            domain: '商务',
            senseKey: 'sense-1',
          ),
          ..._source(
            packId: 'empty.scope',
            id: 'empty-word',
            headword: 'blank',
            domain: '',
            senseKey: 'sense-1',
          ),
          ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
        ],
      );
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      final plan = await LearningLibraryRepository(db).currentPlan();
      expect(plan!.materialIds, isEmpty);
      expect(await db.select(db.learningPlanMaterials).get(), isEmpty);
    });

    test('migrates every candidate wholly inside the old domain', () async {
      final db = _openV13(
        seed: [
          ..._language('en', 'English'),
          ..._pack('pure.a', 'en', 'A'),
          ..._source(
            packId: 'pure.a',
            id: 'a-meeting',
            headword: 'meeting',
            domain: '商务',
            senseKey: 'sense-1',
          ),
          ..._pack('pure.b', 'en', 'B'),
          ..._source(
            packId: 'pure.b',
            id: 'b-contract',
            headword: 'contract',
            domain: '商务',
            senseKey: 'sense-1',
          ),
          ..._pack('outside', 'en', 'Outside'),
          ..._source(
            packId: 'outside',
            id: 'outside-trip',
            headword: 'trip',
            domain: '旅行',
            senseKey: 'sense-1',
          ),
          ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
        ],
      );
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      final plan = await LearningLibraryRepository(db).currentPlan();
      expect(plan!.materialIds, unorderedEquals(['pure.a', 'pure.b']));
      final rows = await db.select(db.learningPlanMaterials).get();
      expect(
        rows.map((row) => row.packId),
        unorderedEquals(['pure.a', 'pure.b']),
      );
    });

    test('preserves valid v13 join-table material selections', () async {
      final db = _openV13(
        seed: [
          ..._language('en', 'English'),
          ..._pack('selected.business', 'en', 'Business'),
          ..._source(
            packId: 'selected.business',
            id: 'business-word',
            headword: 'meeting',
            domain: '商务',
            senseKey: 'sense-1',
          ),
          ..._pack('selected.travel', 'en', 'Travel'),
          ..._source(
            packId: 'selected.travel',
            id: 'travel-word',
            headword: 'trip',
            domain: '旅行',
            senseKey: 'sense-1',
          ),
          ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
          ..._planMaterial('plan', 'selected.business'),
          ..._planMaterial('plan', 'selected.travel'),
        ],
      );
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      final plan = await LearningLibraryRepository(db).currentPlan();
      expect(
        plan!.materialIds,
        unorderedEquals(['selected.business', 'selected.travel']),
      );
      expect(
        await db
            .select(db.learningPlanMaterials)
            .get()
            .then((rows) => rows.map((row) => row.packId)),
        unorderedEquals(['selected.business', 'selected.travel']),
      );
    });

    test(
      'merges canonical history and replays cards from review events',
      () async {
        final question = LearningQuestion(
          id: 'question-a',
          wordId: 'a-meeting',
          type: LearningQuestionType.choice,
          stem: 'Choose the meeting synonym.',
          options: const ['gathering', 'trip'],
          answers: const ['gathering'],
        );
        final questionKey = canonicalQuestionKey(question);
        final questionJson = jsonEncode([
          {
            'id': question.id,
            'type': question.type.jsonValue,
            'stem': question.stem,
            'options': question.options,
            'answers': question.answers,
            'caseSensitive': question.caseSensitive,
          },
        ]);
        final oldBusinessKey = jsonEncode(['en', '商务', 'meeting', 'sense-1']);
        final oldDailyKey = jsonEncode(['en', '日常', 'meeting', 'sense-1']);
        final newKey = canonicalWordKey(
          languageCode: 'en',
          headword: 'meeting',
          senseKey: 'sense-1',
        );
        final db = _openV13(
          seed: [
            ..._language('en', 'English'),
            ..._pack('pure.business', 'en', 'Business'),
            ..._source(
              packId: 'pure.business',
              id: 'a-meeting',
              headword: 'meeting',
              domain: '商务',
              senseKey: 'sense-1',
              questionsJson: questionJson,
            ),
            ..._pack('history.daily', 'en', 'Daily'),
            ..._source(
              packId: 'history.daily',
              id: 'daily-meeting',
              headword: 'meeting',
              domain: '日常',
              senseKey: 'sense-1',
              questionsJson: questionJson,
            ),
            ..._canonical(
              key: oldBusinessKey,
              domain: '商务',
              headword: 'meeting',
              senseKey: 'sense-1',
            ),
            ..._canonical(
              key: oldDailyKey,
              domain: '日常',
              headword: 'meeting',
              senseKey: 'sense-1',
            ),
            ..._canonicalSource(oldBusinessKey, 'pure.business', 'a-meeting'),
            ..._canonicalSource(oldDailyKey, 'history.daily', 'daily-meeting'),
            ..._canonicalQuestion(oldBusinessKey, questionKey),
            ..._canonicalQuestion(oldDailyKey, questionKey),
            ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
            ..._card(oldBusinessKey, cardId: 101, createdAt: _day1),
            ..._card(oldDailyKey, cardId: 102, createdAt: _day1),
            ..._review(
              id: 'review-business',
              wordKey: oldBusinessKey,
              reviewedAt: _day3,
              totalReviews: 1,
            ),
            ..._review(
              id: 'review-daily',
              wordKey: oldDailyKey,
              reviewedAt: _day4,
              totalReviews: 1,
            ),
            ..._attempt(
              id: 'attempt-business',
              wordKey: oldBusinessKey,
              questionKey: questionKey,
              answeredAt: _day3,
            ),
            ..._attempt(
              id: 'attempt-daily',
              wordKey: oldDailyKey,
              questionKey: questionKey,
              answeredAt: _day4,
            ),
            ..._daily(
              wordKey: oldBusinessKey,
              status: 'pending',
              itemType: 'new',
              correctCount: 2,
              wrongCount: 1,
              passedAt: _day4,
            ),
            ..._daily(
              wordKey: oldDailyKey,
              status: 'done',
              itemType: 'review',
              correctCount: 3,
              wrongCount: 2,
              passedAt: _day3,
              ratedAt: _day3,
            ),
            ..._progress(
              wordKey: oldBusinessKey,
              questionKey: questionKey,
              passedAt: _day4,
            ),
            ..._progress(
              wordKey: oldDailyKey,
              questionKey: questionKey,
              passedAt: _day3,
            ),
          ],
        );
        addTearDown(db.close);

        await db.customSelect('SELECT 1').get();

        expect(await db.select(db.canonicalWords).get(), hasLength(1));
        expect(
          await db.select(db.canonicalWords).getSingle().then((row) => row.key),
          newKey,
        );
        expect(
          await db
              .select(db.reviewEvents)
              .get()
              .then((rows) => rows.map((row) => row.id).toSet()),
          {'review-business', 'review-daily'},
        );
        expect(
          await db
              .select(db.attempts)
              .get()
              .then((rows) => rows.map((row) => row.id).toSet()),
          {'attempt-business', 'attempt-daily'},
        );
        expect(
          await db
              .select(db.reviewEvents)
              .get()
              .then((rows) => rows.map((row) => row.canonicalWordKey).toSet()),
          {newKey},
        );
        expect(
          await db
              .select(db.attempts)
              .get()
              .then((rows) => rows.map((row) => row.canonicalWordKey).toSet()),
          {newKey},
        );

        final daily = await db.select(db.dailyItems).getSingle();
        expect(daily.canonicalWordKey, newKey);
        expect(daily.status, 'done');
        expect(daily.itemType, 'review');
        expect(daily.learningCorrectCount, 3);
        expect(daily.reviewWrongCount, 2);
        expect(daily.reviewDictationPassedAt, isNotNull);

        final progress = await db.select(db.questionProgress).getSingle();
        expect(progress.canonicalWordKey, newKey);
        expect(progress.canonicalQuestionKey, questionKey);
        expect(
          progress.passedAt.toUtc(),
          DateTime.fromMillisecondsSinceEpoch(_day3 * 1000, isUtc: true),
        );

        final cards = await db.select(db.learningCards).get();
        expect(cards, hasLength(1));
        expect(cards.single.canonicalWordKey, newKey);
        expect(cards.single.reps, 2);
        expect(
          cards.single.lastReview!.toUtc(),
          DateTime.fromMillisecondsSinceEpoch(_day4 * 1000, isUtc: true),
        );
      },
    );

    test('replays merged histories by reviewedAt, not old counters', () async {
      final oldBusinessKey = jsonEncode(['en', '商务', 'meeting', 'sense-1']);
      final oldDailyKey = jsonEncode(['en', '日常', 'meeting', 'sense-1']);
      final db = _openV13(
        seed: [
          ..._language('en', 'English'),
          ..._canonical(
            key: oldBusinessKey,
            domain: '商务',
            headword: 'meeting',
            senseKey: 'sense-1',
          ),
          ..._canonical(
            key: oldDailyKey,
            domain: '日常',
            headword: 'meeting',
            senseKey: 'sense-1',
          ),
          ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
          ..._review(
            id: 'older-high-counter',
            wordKey: oldBusinessKey,
            reviewedAt: _day3,
            totalReviews: 99,
          ),
          ..._review(
            id: 'newer-low-counter',
            wordKey: oldDailyKey,
            reviewedAt: _day4,
            totalReviews: 1,
          ),
        ],
      );
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      final cards = await db.select(db.learningCards).get();
      expect(cards, hasLength(1));
      expect(cards.single.reps, 2);
      expect(
        cards.single.lastReview!.toUtc(),
        DateTime.fromMillisecondsSinceEpoch(_day4 * 1000, isUtc: true),
      );
    });

    test(
      'merges conflicting review slots from the more advanced daily row',
      () async {
        final oldBusinessKey = jsonEncode(['en', '商务', 'meeting', 'sense-1']);
        final oldDailyKey = jsonEncode(['en', '日常', 'meeting', 'sense-1']);
        final newKey = canonicalWordKey(
          languageCode: 'en',
          headword: 'meeting',
          senseKey: 'sense-1',
        );
        final db = _openV13(
          seed: [
            ..._language('en', 'English'),
            ..._canonical(
              key: oldBusinessKey,
              domain: '商务',
              headword: 'meeting',
              senseKey: 'sense-1',
            ),
            ..._canonical(
              key: oldDailyKey,
              domain: '日常',
              headword: 'meeting',
              senseKey: 'sense-1',
            ),
            ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
            ..._daily(
              wordKey: oldBusinessKey,
              status: 'done',
              itemType: 'review',
              correctCount: 3,
              wrongCount: 1,
              passedAt: _day4,
              learningStage: 'practice',
              reviewDictationQuestionKey: 'dictation-business',
              reviewOtherQuestionKey: 'other-business',
              reviewDictationPassedAt: _day4,
              reviewOtherPassedAt: _day4,
            ),
            ..._daily(
              wordKey: oldDailyKey,
              status: 'pending',
              itemType: 'new',
              correctCount: 2,
              wrongCount: 1,
              passedAt: _day3,
              learningStage: 'after_initial_check',
              reviewDictationQuestionKey: 'dictation-daily',
              reviewOtherQuestionKey: 'other-daily',
              reviewDictationPassedAt: _day3,
              reviewOtherPassedAt: _day3,
            ),
          ],
        );
        addTearDown(db.close);

        await db.customSelect('SELECT 1').get();

        final daily = await db.select(db.dailyItems).getSingle();
        expect(daily.canonicalWordKey, newKey);
        expect(daily.reviewDictationQuestionKey, 'dictation-business');
        expect(daily.reviewOtherQuestionKey, 'other-business');
        expect(
          daily.reviewDictationPassedAt!.toUtc(),
          DateTime.fromMillisecondsSinceEpoch(_day4 * 1000, isUtc: true),
        );
        expect(
          daily.reviewOtherPassedAt!.toUtc(),
          DateTime.fromMillisecondsSinceEpoch(_day4 * 1000, isUtc: true),
        );
      },
    );

    test('renumbers merged review events in canonical chronology', () async {
      final oldBusinessKey = jsonEncode(['en', '商务', 'meeting', 'sense-1']);
      final oldDailyKey = jsonEncode(['en', '日常', 'meeting', 'sense-1']);
      final db = _openV13(
        seed: [
          ..._language('en', 'English'),
          ..._canonical(
            key: oldBusinessKey,
            domain: '商务',
            headword: 'meeting',
            senseKey: 'sense-1',
          ),
          ..._canonical(
            key: oldDailyKey,
            domain: '日常',
            headword: 'meeting',
            senseKey: 'sense-1',
          ),
          ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
          ..._review(
            id: 'older-counter',
            wordKey: oldBusinessKey,
            reviewedAt: _day3,
            totalReviews: 7,
          ),
          ..._review(
            id: 'newer-counter',
            wordKey: oldDailyKey,
            reviewedAt: _day4,
            totalReviews: 7,
          ),
        ],
      );
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      final replay = await StudyRepository(db).reviewEventsForReplay();
      expect(replay.map((event) => event.id), [
        'older-counter',
        'newer-counter',
      ]);
      expect(replay.map((event) => event.totalReviews), [1, 2]);
    });

    test('fresh v15 schema has no domain table or columns', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      expect(db.schemaVersion, 30);
      final table = await db
          .customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type = 'table' AND name = 'learning_domains'",
          )
          .get();
      expect(table, isEmpty);
      for (final name in [
        'source_words',
        'canonical_words',
        'learning_plans',
      ]) {
        final columns = await db.customSelect('PRAGMA table_info($name)').get();
        expect(
          columns.map((row) => row.read<String>('name')),
          isNot(contains('domain')),
          reason: '$name must not keep a domain column',
        );
      }
    });

    test(
      'v14 to v15 adds an empty cache table without touching data',
      () async {
        final db = _openV14(
          seed: [
            ..._language('en', 'English'),
            ..._pack('kept.pack', 'en', 'Kept pack'),
            ..._source(
              packId: 'kept.pack',
              id: 'kept-word',
              headword: 'study',
              domain: 'general',
              senseKey: 'sense-1',
            ),
            ..._canonical(
              key: 'kept-word-key',
              domain: 'general',
              headword: 'study',
              senseKey: 'sense-1',
            ),
            ..._plan(domain: 'general', createdAt: _day1, updatedAt: _day2),
            ..._review(
              id: 'kept-review',
              wordKey: 'kept-word-key',
              reviewedAt: _day3,
              totalReviews: 1,
            ),
          ],
        );
        addTearDown(db.close);

        await db.customSelect('SELECT 1').get();

        expect(db.schemaVersion, 30);
        expect(await db.select(db.pronunciationAudio).get(), isEmpty);
        expect(await db.select(db.learningPacks).get(), hasLength(1));
        expect(await db.select(db.reviewEvents).get(), hasLength(1));
        expect((await db.select(db.learningPacks).getSingle()).id, 'kept.pack');
        expect(
          (await db.select(db.reviewEvents).getSingle()).id,
          'kept-review',
        );
      },
    );

    test('failed v14 migration rolls back and retries cleanly', () async {
      final directory = await Directory.systemTemp.createTemp(
        'langrage-v14-rollback-',
      );
      addTearDown(() async {
        if (directory.existsSync()) {
          await directory.delete(recursive: true);
        }
      });
      final path = p.join(directory.path, 'rollback.sqlite');
      final initial = sqlite3.open(path);
      for (final statement in [
        ..._v13Schema,
        ..._language('en', 'English'),
        ..._legacyDomain('en', 'business', '商务'),
        ..._plan(domain: '商务', createdAt: _day1, updatedAt: _day2),
        ..._review(
          id: 'bad-review',
          wordKey: 'legacy-key',
          reviewedAt: _day3,
          totalReviews: 1,
          rating: 'NotARating',
        ),
        'PRAGMA user_version = 13',
      ]) {
        initial.execute(statement);
      }
      initial.close();

      final failing = AppDatabase.forTesting(NativeDatabase(File(path)));
      await expectLater(
        failing.customSelect('SELECT 1').get(),
        throwsA(anything),
      );
      await failing.close();

      final raw = sqlite3.open(path);
      final version =
          raw.select('PRAGMA user_version').single['user_version'] as int;
      expect(version, 13);
      expect(
        raw
            .select(
              "SELECT name FROM sqlite_master "
              "WHERE type = 'table' AND name = 'learning_domains'",
            )
            .single['name'],
        'learning_domains',
      );
      expect(
        raw
            .select('PRAGMA table_info(learning_plans)')
            .map((row) => row['name']),
        contains('domain'),
      );
      raw.execute(
        "UPDATE review_events SET rating = 'Good' WHERE id = 'bad-review'",
      );
      raw.close();

      final retry = AppDatabase.forTesting(NativeDatabase(File(path)));
      addTearDown(retry.close);
      await retry.customSelect('SELECT 1').get();

      expect(retry.schemaVersion, 30);
      expect(
        await retry
            .customSelect(
              "SELECT name FROM sqlite_master "
              "WHERE type = 'table' AND name = 'learning_domains'",
            )
            .get(),
        isEmpty,
      );
      expect(
        await retry
            .customSelect('PRAGMA table_info(learning_plans)')
            .get()
            .then((rows) => rows.map((row) => row.read<String>('name'))),
        isNot(contains('domain')),
      );
      expect(
        (await retry.select(retry.reviewEvents).getSingle()).rating,
        'Good',
      );
      expect(await retry.select(retry.learningCards).get(), hasLength(1));
    });
  });

  group('v26 to v27 TTS usage defaults migration', () {
    test(
      'copies the legacy active TTS adapter into both empty slots',
      () async {
        final db = AppDatabase.forTesting(
          NativeDatabase.memory(
            setup: (database) {
              for (final statement in [
                '''
                CREATE TABLE tts_settings (
                  space_id TEXT NOT NULL PRIMARY KEY,
                  fish_reference_id TEXT,
                  fish_model TEXT,
                  updated_at INTEGER NOT NULL
                )
              ''',
                '''
                CREATE TABLE voice_provider_profiles (
                  space_id TEXT NOT NULL,
                  modality TEXT NOT NULL,
                  id TEXT NOT NULL,
                  adapter_type TEXT NOT NULL
                )
              ''',
                '''
                CREATE TABLE cloud_active_providers (
                  space_id TEXT NOT NULL,
                  modality TEXT NOT NULL,
                  provider_id TEXT,
                  PRIMARY KEY (space_id, modality)
                )
              ''',
                '''
                INSERT INTO tts_settings
                  (space_id, fish_reference_id, fish_model, updated_at)
                VALUES ('guest', 'legacy-ref', 's3-pro', 1782864000)
              ''',
                '''
                INSERT INTO voice_provider_profiles
                  (space_id, modality, id, adapter_type)
                VALUES ('guest', 'tts', 'builtin-fish-tts', 'fish_tts')
              ''',
                '''
                INSERT INTO cloud_active_providers
                  (space_id, modality, provider_id)
                VALUES ('guest', 'tts', 'builtin-fish-tts')
              ''',
                'PRAGMA user_version = 26',
              ]) {
                database.execute(statement);
              }
            },
          ),
        );
        addTearDown(db.close);

        await db.customSelect('SELECT 1').get();

        final row = await db.select(db.ttsSettings).getSingle();
        expect(row.chatAdapterType, 'fish_tts');
        expect(row.pronunciationAdapterType, 'fish_tts');
        expect(row.ttsDefaultsInitialized, isTrue);
        expect(row.fishReferenceId, 'legacy-ref');
        expect(row.fishModel, 's3-pro');
      },
    );

    test('fills only missing values instead of overwriting choices', () async {
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (database) {
            for (final statement in [
              '''
                  CREATE TABLE tts_settings (
                    space_id TEXT NOT NULL PRIMARY KEY,
                    fish_reference_id TEXT,
                    fish_model TEXT,
                    chat_adapter_type TEXT,
                    pronunciation_adapter_type TEXT,
                    tts_defaults_initialized INTEGER NOT NULL DEFAULT 0,
                    updated_at INTEGER NOT NULL
                  )
                ''',
              '''
                  CREATE TABLE voice_provider_profiles (
                    space_id TEXT NOT NULL,
                    modality TEXT NOT NULL,
                    id TEXT NOT NULL,
                    adapter_type TEXT NOT NULL
                  )
                ''',
              '''
                  CREATE TABLE cloud_active_providers (
                    space_id TEXT NOT NULL,
                    modality TEXT NOT NULL,
                    provider_id TEXT,
                    PRIMARY KEY (space_id, modality)
                  )
                ''',
              '''
                  INSERT INTO tts_settings
                    (space_id, chat_adapter_type, updated_at)
                  VALUES ('guest', 'mimo_tts', 1782864000)
                ''',
              '''
                  INSERT INTO voice_provider_profiles
                    (space_id, modality, id, adapter_type)
                  VALUES ('guest', 'tts', 'builtin-fish-tts', 'fish_tts')
                ''',
              '''
                  INSERT INTO cloud_active_providers
                    (space_id, modality, provider_id)
                  VALUES ('guest', 'tts', 'builtin-fish-tts')
                ''',
              'PRAGMA user_version = 26',
            ]) {
              database.execute(statement);
            }
          },
        ),
      );
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      final row = await db.select(db.ttsSettings).getSingle();
      expect(row.chatAdapterType, 'mimo_tts');
      expect(row.pronunciationAdapterType, 'fish_tts');
      expect(row.ttsDefaultsInitialized, isTrue);
    });
  });
  group('v17 to v18 external pack migration', () {
    AppDatabase openV17() {
      final statements = <String>[
        ..._v17Schema,
        "INSERT INTO learning_packs (id, version, title, description, language_code, language_name, language_native_name, content_hash, is_builtin, source_kind, source_file_name, source_sha256, source_page_count, created_at, updated_at) VALUES ('ext.pack', 1, 'External', NULL, 'en', 'English', NULL, 'hash-1', 0, 'dictionary-data', 'words.db', NULL, NULL, 1783036800, 1783036800)",
        "INSERT INTO source_words (pack_id, id, sort_index, headword, reading, part_of_speech, sense_key, definitions_json, examples_json, forms_json, questions_json) VALUES ('ext.pack', 'word-1', 0, 'journey', NULL, NULL, 'journey', '[\"旅行\"]', '[]', '[]', '[]')",
        "INSERT INTO learning_plans (id, language_code, daily_new_count, singleton, created_at, updated_at) VALUES ('plan', 'en', 10, 1, 1783036800, 1783036800)",
        "INSERT INTO learning_plan_materials (plan_id, pack_id) VALUES ('plan', 'ext.pack')",
        "INSERT INTO learning_cards (card_id, card_key, plan_id, canonical_word_key, stability, difficulty, due_date, last_review, elapsed_days, scheduled_days, reps, lapses, state, learning_step_index, created_at, updated_at) VALUES (1, 'card-1', 'plan', 'x', 1.0, 2.0, 1783036800, NULL, 0, 0, 0, 0, 'newCard', NULL, 1783036800, 1783036800)",
        'PRAGMA user_version = 17',
      ];
      return AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (database) {
            for (final statement in statements) {
              database.execute(statement);
            }
          },
        ),
      );
    }

    test('migrates v17 fixture preserving data', () async {
      final db = openV17();
      addTearDown(db.close);

      await db.customSelect('SELECT 1').get();

      expect(db.schemaVersion, 30);
      final packs = await db.select(db.learningPacks).get();
      expect(packs, hasLength(1));
      expect(packs.single.id, 'ext.pack');
      expect(packs.single.storageKind, isNull);
      expect(packs.single.relativePath, isNull);
      expect(packs.single.wordCount, isNull);
      expect(packs.single.questionCount, isNull);
      final words = await db.select(db.sourceWords).get();
      expect(words.single.headword, 'journey');
      final plans = await db.select(db.learningPlans).get();
      expect(plans.single.dailyNewCount, 10);
      expect(await db.select(db.learningPlanMaterials).get(), hasLength(1));
      final cards = await db.select(db.learningCards).get();
      expect(cards.single.canonicalWordKey, 'x');
      expect(cards.single.lastReview, isNull);
    });

    test('replays partial v18 migration adding missing columns', () async {
      // Simulate a device that died after the first ALTER TABLE executed but
      // before user_version advanced: storage_kind exists, the rest do not.
      final partialSchema = _v17Schema
          .map(
            (statement) => statement.contains('CREATE TABLE learning_packs')
                ? statement.replaceAll(
                    'PRIMARY KEY (id)',
                    'storage_kind TEXT NULL, PRIMARY KEY (id)',
                  )
                : statement,
          )
          .toList();
      final db = AppDatabase.forTesting(
        NativeDatabase.memory(
          setup: (database) {
            for (final statement in [
              ...partialSchema,
              'PRAGMA user_version = 17',
            ]) {
              database.execute(statement);
            }
          },
        ),
      );
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();

      expect(db.schemaVersion, 30);
      final columns = await db
          .customSelect('PRAGMA table_info(learning_packs)')
          .get();
      final names = columns.map((row) => row.read<String>('name')).toSet();
      expect(
        names,
        containsAll([
          'storage_kind',
          'relative_path',
          'word_count',
          'question_count',
        ]),
      );
    });

    test('creates v18 columns nullable', () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();
      expect(db.schemaVersion, 30);
      final columns = await db
          .customSelect('PRAGMA table_info(learning_packs)')
          .get();
      final names = columns.map((row) => row.read<String>('name')).toSet();
      expect(
        names,
        containsAll([
          'storage_kind',
          'relative_path',
          'word_count',
          'question_count',
        ]),
      );
    });
  });

  group('v18 to v19 startup indexes', () {
    Future<Set<String>> startupIndexes(AppDatabase db) async {
      final rows = await db
          .customSelect(
            "SELECT name FROM sqlite_master "
            "WHERE type = 'index' AND name IN ("
            "'learning_cards_plan_word', "
            "'daily_items_plan_word_date'"
            ")",
          )
          .get();
      return rows.map((row) => row.read<String>('name')).toSet();
    }

    test('adds both indexes when upgrading from v18', () async {
      final directory = await Directory.systemTemp.createTemp('langrage-v19-');
      addTearDown(() async {
        await directory.delete(recursive: true);
      });
      final file = File(p.join(directory.path, 'langrage.sqlite'));

      var db = AppDatabase.forTesting(NativeDatabase(file));
      await db.customSelect('SELECT 1').get();
      await db.customStatement('DROP INDEX learning_cards_plan_word');
      await db.customStatement('DROP INDEX daily_items_plan_word_date');
      await db.customStatement('PRAGMA user_version = 18');
      await db.close();

      db = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();

      expect(
        await startupIndexes(db),
        containsAll({'learning_cards_plan_word', 'daily_items_plan_word_date'}),
      );
    });

    test('replays when only one startup index already exists', () async {
      final directory = await Directory.systemTemp.createTemp('langrage-v19-');
      addTearDown(() async {
        await directory.delete(recursive: true);
      });
      final file = File(p.join(directory.path, 'langrage.sqlite'));

      var db = AppDatabase.forTesting(NativeDatabase(file));
      await db.customSelect('SELECT 1').get();
      await db.customStatement('DROP INDEX daily_items_plan_word_date');
      await db.customStatement('PRAGMA user_version = 18');
      await db.close();

      db = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();

      expect(
        await startupIndexes(db),
        containsAll({'learning_cards_plan_word', 'daily_items_plan_word_date'}),
      );
    });
  });

  group('v20 to v21 learning dictation migration', () {
    test(
      'adds nullable dictation progress without changing pending state',
      () async {
        final db = AppDatabase.forTesting(
          NativeDatabase.memory(
            setup: (database) {
              for (final statement in [
                ..._v13Schema,
                '''
                INSERT INTO learning_plans (
                  id, language_code, domain, daily_new_count, singleton,
                  created_at, updated_at
                ) VALUES ('plan', 'en', 'business', 10, 1, $_day1, $_day2)
              ''',
                '''
                INSERT INTO daily_items (
                  plan_id, local_date, canonical_word_key, item_type, status,
                  learning_stage, learning_correct_count,
                  learning_wrong_streak, learning_relearn_count,
                  review_wrong_count, created_at
                ) VALUES (
                  'plan', '2026-11-04', 'word', 'new', 'pending',
                  'practice', 2, 1, 0, 0, $_day4
                )
              ''',
                'PRAGMA user_version = 20',
              ]) {
                database.execute(statement);
              }
            },
          ),
        );
        addTearDown(db.close);

        await db.customSelect('SELECT 1').get();

        expect(db.schemaVersion, 30);
        final row = await db.select(db.dailyItems).getSingle();
        expect(row.learningDictationPassedAt, isNull);
        expect(row.learningCorrectCount, 2);
        expect(row.status, DailyItemStatus.pending.wire);
      },
    );
  });

  test('v21 to v22 fish tts migration', () async {
    final db = _openV21ChatSession();
    addTearDown(db.close);

    await db.customSelect('SELECT 1').get();

    final row = await db.select(db.chatSessions).getSingle();
    final session = LocalSessionRowSupport(db).sessionFromRow(row);

    expect(db.schemaVersion, 30);
    expect(session.ttsContext.provider, TtsProviderKind.mimo);
    expect(session.ttsContext.fishReferenceId, isNull);
    expect(session.ttsContext.fishModel, isNull);
    expect(await db.select(db.ttsSettings).get(), isEmpty);
  });
  test(
    'v23 to v24 fish voice migration seeds one default voice per space',
    () async {
      final directory = await Directory.systemTemp.createTemp('langrage-v24-');
      addTearDown(() async {
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      });
      final file = p.join(directory.path, 'db.sqlite');

      final first = AppDatabase.forTesting(NativeDatabase(File(file)));
      await first.customSelect('SELECT 1').get();
      Future<void> seedLegacy(String spaceId, String referenceId) {
        return first
            .into(first.ttsSettings)
            .insert(
              TtsSettingsCompanion.insert(
                spaceId: spaceId,
                fishReferenceId: Value(referenceId),
                updatedAt: DateTime.utc(2026, 12, 4),
              ),
            );
      }

      await seedLegacy('guest', 'legacy-fish-ref');
      await seedLegacy('user:7', 'user-legacy-ref');
      // A space without a legacy Fish reference must stay empty.
      await first
          .into(first.ttsSettings)
          .insert(
            TtsSettingsCompanion.insert(
              spaceId: 'user:8',
              updatedAt: DateTime.utc(2026, 12, 4),
            ),
          );
      await first.customStatement('DROP TABLE fish_voices');
      await first.customStatement('PRAGMA user_version = 23');
      await first.close();

      final db = AppDatabase.forTesting(NativeDatabase(File(file)));
      addTearDown(db.close);
      await db.customSelect('SELECT 1').get();

      expect(db.schemaVersion, 30);
      final version = await db.customSelect('PRAGMA user_version').get();
      expect(version.single.read<int>('user_version'), 30);

      final voices = await db.select(db.fishVoices).get();
      expect(voices, hasLength(2));
      final bySpace = {for (final voice in voices) voice.spaceId: voice};
      expect(bySpace['guest']!.name, '默认 Fish 声音');
      expect(bySpace['guest']!.referenceId, 'legacy-fish-ref');
      expect(bySpace['user:7']!.name, '默认 Fish 声音');
      expect(bySpace['user:7']!.referenceId, 'user-legacy-ref');
      expect(bySpace.containsKey('user:8'), isFalse);

      final indexes = await db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'index' "
            "AND name = 'fish_voices_space_updated'",
          )
          .get();
      expect(indexes, isNotEmpty);
    },
  );

  test('fish voice migration is replay-safe', () async {
    final directory = await Directory.systemTemp.createTemp('langrage-v24-');
    addTearDown(() async {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    });
    final file = p.join(directory.path, 'db.sqlite');

    final first = AppDatabase.forTesting(NativeDatabase(File(file)));
    await first.customSelect('SELECT 1').get();
    await first
        .into(first.ttsSettings)
        .insert(
          TtsSettingsCompanion.insert(
            spaceId: 'guest',
            fishReferenceId: const Value('legacy-fish-ref'),
            updatedAt: DateTime.utc(2026, 12, 4),
          ),
        );
    await first.close();

    for (var round = 0; round < 2; round++) {
      final db = AppDatabase.forTesting(NativeDatabase(File(file)));
      await db.customSelect('SELECT 1').get();
      // Simulate a lost version bump so the migration runs again.
      await db.customStatement('PRAGMA user_version = 23');
      await db.close();
    }

    final db = AppDatabase.forTesting(NativeDatabase(File(file)));
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();

    expect(db.schemaVersion, 30);
    expect(await db.select(db.fishVoices).get(), hasLength(1));
    final voice = await db.select(db.fishVoices).getSingle();
    expect(voice.name, '默认 Fish 声音');
    expect(voice.referenceId, 'legacy-fish-ref');
  });
}

const List<String> _v25UnifiedCloudMigrationFixture = [
  '''
    CREATE TABLE llm_profiles (
      id TEXT NOT NULL PRIMARY KEY,
      space_id TEXT NOT NULL,
      display_name TEXT NOT NULL,
      protocol TEXT NOT NULL,
      base_url TEXT NOT NULL,
      endpoint_path TEXT NOT NULL,
      model_id TEXT NOT NULL,
      auth_header_name TEXT,
      auth_value_template TEXT,
      anthropic_version TEXT,
      max_output_tokens INTEGER NOT NULL DEFAULT 4096,
      extra_headers_json TEXT NOT NULL DEFAULT '{}',
      extra_query_json TEXT NOT NULL DEFAULT '{}',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    )
  ''',
  '''
    CREATE TABLE llm_active_profiles (
      space_id TEXT NOT NULL PRIMARY KEY,
      profile_id TEXT REFERENCES llm_profiles(id) ON DELETE SET NULL
    )
  ''',
  '''INSERT INTO llm_profiles VALUES ('legacy-llm', 'guest', 'Legacy', 'openai_chat_completions', 'https://legacy.example.com/v1', 'chat/completions', 'legacy-model', 'Authorization', 'Bearer {{apiKey}}', NULL, 4096, '{}', '{}', 1782864000, 1782864000)''',
  '''INSERT INTO llm_active_profiles VALUES ('guest', 'legacy-llm')''',
  '''
    CREATE TABLE tts_settings (
      space_id TEXT NOT NULL PRIMARY KEY,
      fish_reference_id TEXT,
      fish_model TEXT,
      updated_at INTEGER NOT NULL
    )
  ''',
  '''INSERT INTO tts_settings VALUES ('guest', 'legacy-fish-ref', 's1', 1782864000)''',
  '''
    CREATE TABLE fish_voices (
      id TEXT NOT NULL PRIMARY KEY,
      space_id TEXT NOT NULL,
      name TEXT NOT NULL,
      reference_id TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      UNIQUE (space_id, reference_id)
    )
  ''',
  '''INSERT INTO fish_voices VALUES ('fish-voice', 'guest', 'Default', 'legacy-fish-ref', 1782864000, 1782864000)''',
  '''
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
      role_snapshot_json TEXT,
      snapshot_voice_asset_id TEXT,
      auto_play INTEGER NOT NULL,
      conversation_number INTEGER,
      scene_json TEXT,
      scene_confirmed_at INTEGER,
      scene_opening_message_id TEXT,
      tts_provider TEXT NOT NULL DEFAULT 'mimo',
      fish_reference_id TEXT,
      fish_model TEXT,
      status TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL
    )
  ''',
  '''INSERT INTO chat_sessions VALUES ('chat-a', 'guest', 'A', 'general', 'en', 'English', NULL, NULL, NULL, NULL, '{}', NULL, NULL, 0, 1, NULL, NULL, NULL, 'fish', 'legacy-fish-ref', 's1', 'complete', 1782864000, 1782864000)''',
  '''
    CREATE TABLE sentence_practice_sessions (
      id TEXT NOT NULL PRIMARY KEY,
      language_code TEXT NOT NULL,
      language_name TEXT NOT NULL,
      exercise_mode TEXT NOT NULL,
      difficulty TEXT NOT NULL,
      topic TEXT,
      content_source TEXT NOT NULL,
      source_plan_id TEXT,
      question_count INTEGER NOT NULL,
      status TEXT NOT NULL DEFAULT 'inProgress',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      completed_at INTEGER
    )
  ''',
  '''INSERT INTO sentence_practice_sessions VALUES ('practice-a', 'en', 'English', 'sentence', 'a1', NULL, 'ai', NULL, 5, 'inProgress', 1782864000, 1782864000, NULL)''',
];

const List<String> _v24PracticeMigrationFixture = [
  '''
    CREATE TABLE learning_plans (
      id TEXT NOT NULL,
      language_code TEXT NOT NULL,
      daily_new_count INTEGER NOT NULL DEFAULT 10,
      singleton INTEGER NOT NULL DEFAULT 1 CHECK (singleton = 1),
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id),
      UNIQUE (singleton)
    )
  ''',
  '''
    CREATE TABLE daily_items (
      plan_id TEXT NOT NULL
        REFERENCES learning_plans (id) ON DELETE CASCADE,
      local_date TEXT NOT NULL,
      canonical_word_key TEXT NOT NULL,
      item_type TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending',
      rated_at INTEGER NULL,
      learning_stage TEXT NOT NULL DEFAULT 'card',
      learning_correct_count INTEGER NOT NULL DEFAULT 0,
      learning_wrong_streak INTEGER NOT NULL DEFAULT 0,
      learning_relearn_count INTEGER NOT NULL DEFAULT 0,
      learning_dictation_passed_at INTEGER NULL,
      review_dictation_question_key TEXT NULL,
      review_other_question_key TEXT NULL,
      review_dictation_passed_at INTEGER NULL,
      review_other_passed_at INTEGER NULL,
      review_wrong_count INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (plan_id, local_date, canonical_word_key)
    )
  ''',
  '''
    INSERT INTO learning_plans (
      id, language_code, daily_new_count, singleton, created_at, updated_at
    ) VALUES ('plan', 'en', 10, 1, 1782864000, 1782864000)
  ''',
  '''
    INSERT INTO daily_items (
      plan_id, local_date, canonical_word_key, item_type, status, rated_at,
      learning_stage, learning_correct_count, learning_wrong_streak,
      learning_relearn_count, learning_dictation_passed_at,
      review_dictation_question_key, review_other_question_key,
      review_dictation_passed_at, review_other_passed_at, review_wrong_count,
      created_at
    ) VALUES (
      'plan', '2026-12-07', 'preserved-word', 'newItem', 'pending', NULL,
      'card', 2, 0, 0, NULL, NULL, NULL, NULL, NULL, 0, 1782864000
    )
  ''',
];

AppDatabase _openV24DatabaseWithDailyItem() {
  return AppDatabase.forTesting(
    NativeDatabase.memory(
      setup: (database) {
        for (final statement in [
          ..._v24PracticeMigrationFixture,
          'PRAGMA user_version = 24',
        ]) {
          database.execute(statement);
        }
      },
    ),
  );
}

const int _day1 = 1782864000;
const int _day2 = 1782950400;
const int _day3 = 1783036800;
const int _day4 = 1783123200;

AppDatabase _openV13({List<String> seed = const []}) {
  final statements = <String>[
    ..._v13Schema,
    ...seed,
    'PRAGMA user_version = 13',
  ];
  return AppDatabase.forTesting(
    NativeDatabase.memory(
      setup: (database) {
        for (final statement in statements) {
          database.execute(statement);
        }
      },
    ),
  );
}

AppDatabase _openV14({List<String> seed = const []}) {
  final statements = <String>[
    ..._v13Schema,
    ...seed,
    'PRAGMA user_version = 14',
  ];
  return AppDatabase.forTesting(
    NativeDatabase.memory(
      setup: (database) {
        for (final statement in statements) {
          database.execute(statement);
        }
      },
    ),
  );
}

AppDatabase _openV21ChatSession() {
  return AppDatabase.forTesting(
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
            role_snapshot_json TEXT NULL,
            snapshot_voice_asset_id TEXT NULL,
            auto_play INTEGER NOT NULL,
            conversation_number INTEGER NULL,
            scene_json TEXT NULL,
            scene_confirmed_at INTEGER NULL,
            scene_opening_message_id TEXT NULL,
            status TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');
        database.execute('''
          INSERT INTO chat_sessions (
            id, space_id, title, mode, language_code, language_name, level,
            domain_code, domain_name, topic, voice_snapshot_json,
            role_snapshot_json, snapshot_voice_asset_id, auto_play,
            conversation_number, scene_json, scene_confirmed_at,
            scene_opening_message_id, status, created_at, updated_at
          ) VALUES (
            'legacy-session', 'guest', 'Legacy', 'general', NULL, NULL, NULL,
            NULL, NULL, NULL, '{}', NULL, NULL, 1, NULL, NULL, NULL, NULL,
            'active', 1, 1
          )
        ''');
        database.execute('PRAGMA user_version = 21');
      },
    ),
  );
}

const List<String> _v13Schema = [
  '''
    CREATE TABLE learning_languages (
      code TEXT NOT NULL,
      name TEXT NOT NULL,
      native_name TEXT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (code)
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
      is_builtin INTEGER NOT NULL DEFAULT 0,
      source_kind TEXT NULL,
      source_file_name TEXT NULL,
      source_sha256 TEXT NULL,
      source_page_count INTEGER NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id)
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
      sense_key TEXT NOT NULL,
      definitions_json TEXT NOT NULL,
      examples_json TEXT NOT NULL DEFAULT '[]',
      forms_json TEXT NOT NULL DEFAULT '[]',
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
      sense_key TEXT NOT NULL,
      definitions_json TEXT NOT NULL,
      examples_json TEXT NOT NULL DEFAULT '[]',
      forms_json TEXT NOT NULL DEFAULT '[]',
      PRIMARY KEY (key)
    )
  ''',
  '''
    CREATE TABLE canonical_word_sources (
      canonical_word_key TEXT NOT NULL REFERENCES canonical_words (key),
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
      canonical_word_key TEXT NOT NULL REFERENCES canonical_words (key),
      key TEXT NOT NULL,
      sort_index INTEGER NOT NULL,
      type TEXT NOT NULL,
      form_key TEXT NULL,
      stem TEXT NOT NULL,
      options_json TEXT NOT NULL DEFAULT '[]',
      answers_json TEXT NOT NULL,
      explanation TEXT NULL,
      case_sensitive INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (canonical_word_key, key)
    )
  ''',
  '''
    CREATE TABLE learning_plans (
      id TEXT NOT NULL,
      language_code TEXT NOT NULL,
      domain TEXT NOT NULL,
      daily_new_count INTEGER NOT NULL DEFAULT 10,
      singleton INTEGER NOT NULL DEFAULT 1,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id),
      UNIQUE (singleton)
    )
  ''',
  '''
    CREATE TABLE learning_plan_materials (
      plan_id TEXT NOT NULL REFERENCES learning_plans (id) ON DELETE CASCADE,
      pack_id TEXT NOT NULL REFERENCES learning_packs (id) ON DELETE CASCADE,
      PRIMARY KEY (plan_id, pack_id)
    )
  ''',
  '''
    CREATE INDEX learning_plan_materials_pack
      ON learning_plan_materials (pack_id)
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
      correct INTEGER NOT NULL,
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
      learning_stage TEXT NOT NULL DEFAULT 'card',
      learning_correct_count INTEGER NOT NULL DEFAULT 0,
      learning_wrong_streak INTEGER NOT NULL DEFAULT 0,
      learning_relearn_count INTEGER NOT NULL DEFAULT 0,
      review_dictation_question_key TEXT NULL,
      review_other_question_key TEXT NULL,
      review_dictation_passed_at INTEGER NULL,
      review_other_passed_at INTEGER NULL,
      review_wrong_count INTEGER NOT NULL DEFAULT 0,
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
      PRIMARY KEY (
        plan_id, local_date, canonical_word_key, canonical_question_key
      )
    )
  ''',
  '''
    CREATE TABLE learning_domains (
      language_code TEXT NOT NULL REFERENCES learning_languages (code),
      identity TEXT NOT NULL,
      name TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (language_code, identity)
    )
  ''',
];

List<String> _language(String code, String name) => [
  '''
    INSERT INTO learning_languages
      (code, name, native_name, created_at, updated_at)
    VALUES ('$code', '$name', NULL, $_day1, $_day1)
  ''',
];

List<String> _pack(String id, String language, String title) => [
  '''
    INSERT INTO learning_packs (
      id, version, title, description, language_code, language_name,
      language_native_name, content_hash, is_builtin, source_kind,
      source_file_name, source_sha256, source_page_count, created_at, updated_at
    ) VALUES (
      '$id', 1, '$title', NULL, '$language', 'English', NULL,
      'hash-$id', 0, 'generated', NULL, NULL, NULL, $_day1, $_day1
    )
  ''',
];

List<String> _source({
  required String packId,
  required String id,
  required String headword,
  required String domain,
  required String senseKey,
  String questionsJson = '[]',
}) => [
  '''
    INSERT INTO source_words (
      pack_id, id, sort_index, headword, domain, reading, part_of_speech,
      sense_key, definitions_json, examples_json, forms_json, questions_json
    ) VALUES (
      '$packId', '$id', 0, '$headword', '$domain', NULL, NULL,
      '$senseKey', '["definition"]', '[]', '[]', '$questionsJson'
    )
  ''',
];

List<String> _canonical({
  required String key,
  required String domain,
  required String headword,
  required String senseKey,
}) => [
  '''
    INSERT INTO canonical_words (
      key, language_code, domain, headword, reading, part_of_speech,
      sense_key, definitions_json, examples_json, forms_json
    ) VALUES (
      '$key', 'en', '$domain', '$headword', NULL, NULL,
      '$senseKey', '["definition"]', '[]', '[]'
    )
  ''',
];

List<String> _canonicalSource(String key, String packId, String sourceWordId) =>
    [
      '''
    INSERT INTO canonical_word_sources
      (canonical_word_key, pack_id, source_word_id)
    VALUES ('$key', '$packId', '$sourceWordId')
  ''',
    ];

List<String> _canonicalQuestion(String wordKey, String questionKey) => [
  '''
    INSERT INTO canonical_questions (
      canonical_word_key, key, sort_index, type, form_key, stem,
      options_json, answers_json, explanation, case_sensitive
    ) VALUES (
      '$wordKey', '$questionKey', 0, 'choice', NULL,
      'Choose the meeting synonym.', '["gathering","trip"]',
      '["gathering"]', NULL, 0
    )
  ''',
];

List<String> _plan({
  required String domain,
  required int createdAt,
  required int updatedAt,
}) => [
  '''
    INSERT INTO learning_plans (
      id, language_code, domain, daily_new_count, singleton, created_at,
      updated_at
    ) VALUES ('plan', 'en', '$domain', 10, 1, $createdAt, $updatedAt)
  ''',
];

List<String> _planMaterial(String planId, String packId) => [
  '''
    INSERT INTO learning_plan_materials (plan_id, pack_id)
    VALUES ('$planId', '$packId')
  ''',
];

List<String> _legacyDomain(String languageCode, String identity, String name) =>
    [
      '''
    INSERT INTO learning_domains
      (language_code, identity, name, created_at, updated_at)
    VALUES ('$languageCode', '$identity', '$name', $_day1, $_day1)
  ''',
    ];

List<String> _card(
  String wordKey, {
  required int cardId,
  required int createdAt,
}) => [
  '''
    INSERT INTO learning_cards (
      card_id, card_key, plan_id, canonical_word_key, stability, difficulty,
      due_date, last_review, elapsed_days, scheduled_days, reps, lapses,
      state, learning_step_index, created_at, updated_at
    ) VALUES (
      $cardId, 'old/$cardId', 'plan', '$wordKey', 1.0, 1.0,
      $createdAt, NULL, 0, 0, 0, 0, 'newCard', NULL, $createdAt, $createdAt
    )
  ''',
];

List<String> _review({
  required String id,
  required String wordKey,
  required int reviewedAt,
  required int totalReviews,
  String rating = 'Good',
}) => [
  '''
    INSERT INTO review_events (
      id, plan_id, canonical_word_key, rating, reviewed_at,
      algorithm_version, elapsed_days, scheduled_days, stability, difficulty,
      card_phase, learning_step_index, reps, lapses, total_reviews
    ) VALUES (
      '$id', 'plan', '$wordKey', '$rating', $reviewedAt,
      'fsrs-2.0.1', 0, 1, 1.0, 1.0,
      'learning', 0, 1, 0, $totalReviews
    )
  ''',
];

List<String> _attempt({
  required String id,
  required String wordKey,
  required String questionKey,
  required int answeredAt,
}) => [
  '''
    INSERT INTO attempts (
      id, plan_id, canonical_word_key, canonical_question_key, answered_at,
      answer_json, correct
    ) VALUES (
      '$id', 'plan', '$wordKey', '$questionKey', $answeredAt,
      '{"text":"gathering"}', 1
    )
  ''',
];

List<String> _daily({
  required String wordKey,
  required String status,
  required String itemType,
  required int correctCount,
  required int wrongCount,
  required int passedAt,
  int? ratedAt,
  String learningStage = 'practice',
  String reviewDictationQuestionKey = 'dictation-a',
  String reviewOtherQuestionKey = 'other-a',
  int? reviewDictationPassedAt,
  int? reviewOtherPassedAt,
}) => [
  '''
    INSERT INTO daily_items (
      plan_id, local_date, canonical_word_key, item_type, status, rated_at,
      learning_stage, learning_correct_count, learning_wrong_streak,
      learning_relearn_count, review_dictation_question_key,
      review_other_question_key, review_dictation_passed_at,
      review_other_passed_at, review_wrong_count, created_at
    ) VALUES (
      'plan', '2026-11-04', '$wordKey', '$itemType', '$status',
      ${ratedAt ?? 'NULL'}, '$learningStage', $correctCount, 1, 1,
      '$reviewDictationQuestionKey', '$reviewOtherQuestionKey',
      ${reviewDictationPassedAt ?? passedAt},
      ${reviewOtherPassedAt ?? passedAt}, $wrongCount, $_day1
    )
  ''',
];

List<String> _progress({
  required String wordKey,
  required String questionKey,
  required int passedAt,
}) => [
  '''
    INSERT INTO question_progress (
      plan_id, local_date, canonical_word_key, canonical_question_key, passed_at
    ) VALUES ('plan', '2026-11-04', '$wordKey', '$questionKey', $passedAt)
  ''',
];

const List<String> _v17Schema = [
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
      is_builtin INTEGER NOT NULL DEFAULT 0,
      source_kind TEXT NULL,
      source_file_name TEXT NULL,
      source_sha256 TEXT NULL,
      source_page_count INTEGER NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id)
    )
  ''',
  '''
    CREATE TABLE source_words (
      pack_id TEXT NOT NULL REFERENCES learning_packs (id) ON DELETE CASCADE,
      id TEXT NOT NULL,
      sort_index INTEGER NOT NULL,
      headword TEXT NOT NULL,
      reading TEXT NULL,
      part_of_speech TEXT NULL,
      sense_key TEXT NOT NULL,
      definitions_json TEXT NOT NULL,
      examples_json TEXT NOT NULL DEFAULT '[]',
      forms_json TEXT NOT NULL DEFAULT '[]',
      questions_json TEXT NOT NULL DEFAULT '[]',
      PRIMARY KEY (pack_id, id)
    )
  ''',
  '''
    CREATE TABLE learning_plans (
      id TEXT NOT NULL,
      language_code TEXT NOT NULL,
      daily_new_count INTEGER NOT NULL DEFAULT 10,
      singleton INTEGER NOT NULL DEFAULT 1 CHECK (singleton = 1),
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (id)
    )
  ''',
  '''
    CREATE TABLE learning_plan_materials (
      plan_id TEXT NOT NULL REFERENCES learning_plans (id) ON DELETE CASCADE,
      pack_id TEXT NOT NULL REFERENCES learning_packs (id) ON DELETE CASCADE,
      PRIMARY KEY (plan_id, pack_id)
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
];
