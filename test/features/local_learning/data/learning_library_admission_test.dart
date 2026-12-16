import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_external_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:path/path.dart' as p;

import '../../../support/learning_content_sqlite_fixtures.dart';

final DateTime _now = DateTime.utc(2026, 11, 16, 8);

LearningWord _word(String id, String headword) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: headword,
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: [headword],
    questions: [
      LearningQuestion(
        id: '$id.choice',
        wordId: id,
        type: LearningQuestionType.choice,
        stem: 'Choose $headword.',
        options: [headword, 'other'],
        answers: [headword],
      ),
      LearningQuestion(
        id: '$id.fill',
        wordId: id,
        type: LearningQuestionType.fillBlank,
        formKey: 'base',
        stem: 'Write: ___',
        answers: [headword],
      ),
      LearningQuestion(
        id: '$id.dict',
        wordId: id,
        type: LearningQuestionType.dictation,
        formKey: 'base',
        stem: 'Listen and type.',
        answers: [headword],
      ),
    ],
  );
}

LearningWord _emptyWord(String id, String headword, String definition) =>
    LearningWord(
      id: id,
      headword: headword,
      senseKey: headword,
      forms: [LearningForm(key: 'base', text: headword)],
      definitions: [definition],
      questions: const [],
    );

LearningPack _inlinePack(String id, List<LearningWord> words) {
  return LearningPack(
    id: id,
    version: 1,
    title: 'Inline $id',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: words,
  );
}

void main() {
  late Directory externalDir;
  late AppDatabase db;
  late LearningLibraryExternalStore store;
  late LearningLibraryRepository repo;
  late MasteredWordStore mastered;

  setUp(() {
    externalDir = Directory.systemTemp.createTempSync(
      'langrage-admission-test-',
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = LearningLibraryExternalStore(
      db,
      directoryResolver: () async => externalDir,
    );
    repo = LearningLibraryRepository(
      db,
      clock: FixedLearningClock(_now),
      externalStore: store,
    );
    mastered = MasteredWordStore(db);
  });

  tearDown(() {
    db.close();
    externalDir.deleteSync(recursive: true);
  });

  /// Registers a real SQLite fixture as a legacy external pack: the words
  /// stay in the backing file and only metadata rows are written.
  Future<void> importExternalPacks(
    List<LearningPack> packs, {
    bool clearQuestions = false,
  }) async {
    final bytes = await buildLearningContentSqlite(packs: packs);
    final stored = clearQuestions ? clearSqliteQuestions(bytes) : bytes;
    final fileName = store.externalFileName(
      packs.length == 1
          ? packs.single.id
          : 'multi-${packs.map((pack) => pack.id).join('.')}',
      'db',
    );
    final staged = await store.stageExternalFile(stored, fileName: fileName);
    await db.transaction(() async {
      for (final pack in packs) {
        await store.registerPack(pack: pack, staged: staged, now: _now);
      }
    });
    await store.commitStaged(staged);
  }

  Future<void> importExternalPack(
    String packId, {
    required List<LearningWord> words,
    String title = 'External',
    bool clearQuestions = false,
  }) {
    return importExternalPacks([
      LearningPack(
        id: packId,
        version: 1,
        title: title,
        language: const LearningLanguage(code: 'en', name: 'English'),
        words: words,
      ),
    ], clearQuestions: clearQuestions);
  }

  LearningPlan plan(List<String> materialIds, {int dailyNewCount = 10}) {
    return LearningPlan(
      id: 'plan',
      languageCode: 'en',
      materialIds: materialIds,
      dailyNewCount: dailyNewCount,
      createdAt: _now,
      updatedAt: _now,
    );
  }

  test('admits external words up to the remaining quota', () async {
    await repo.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(
          packs: [
            _inlinePack('inline.pack', [
              _word('inline-a', 'alpha'),
              _word('inline-b', 'beta'),
            ]),
          ],
        ),
      ),
    );
    await importExternalPack(
      'ext.pack',
      words: [_word('ext-1', 'gamma'), _word('ext-2', 'delta')],
    );
    final current = plan(['inline.pack', 'ext.pack'], dailyNewCount: 3);
    await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 3,
    );

    final admitted = await repo.admitExternalWords(current);

    expect(admitted, 1);
    final words = await db.select(db.canonicalWords).get();
    final headwords = words.map((row) => row.headword).toSet();
    expect(headwords, containsAll(['alpha', 'beta', 'gamma']));
    expect(headwords, isNot(contains('delta')));
  });

  test('inline words fill the quota first', () async {
    await repo.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(
          packs: [
            _inlinePack('inline.pack', [
              _word('inline-a', 'alpha'),
              _word('inline-b', 'beta'),
            ]),
          ],
        ),
      ),
    );
    await importExternalPack('ext.pack', words: [_word('ext-1', 'gamma')]);
    final current = plan(['inline.pack', 'ext.pack'], dailyNewCount: 2);
    await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 2,
    );

    final admitted = await repo.admitExternalWords(current);

    expect(admitted, 0);
    final headwords = (await db.select(db.canonicalWords).get())
        .map((row) => row.headword)
        .toSet();
    expect(headwords, {'alpha', 'beta'});
  });

  test('skips already admitted and mastered candidates', () async {
    await importExternalPack(
      'ext.pack',
      words: [_word('ext-1', 'gamma'), _word('ext-2', 'delta')],
    );
    final current = plan(['ext.pack'], dailyNewCount: 10);
    await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 10,
    );

    expect(await repo.admitExternalWords(current), 2);
    expect(await repo.admitExternalWords(current), 0);

    final wordKey = (await db.select(db.canonicalWords).get())
        .firstWhere((row) => row.headword == 'gamma')
        .key;
    await mastered.markMastered(
      canonicalWordKey: wordKey,
      languageCode: 'en',
      masteredAt: _now,
    );
    // A re-imported identical file is a no-op; force a new file to retest.
    // Mastered words never re-admit: simulate by removing the source rows.
    await db.customStatement("DELETE FROM source_words WHERE id = 'ext-1'");
    await db.customStatement(
      "DELETE FROM canonical_word_sources WHERE source_word_id = 'ext-1'",
    );
    await db.customStatement(
      "DELETE FROM canonical_questions WHERE canonical_word_key = '$wordKey'",
    );
    await db.customStatement(
      "DELETE FROM canonical_words WHERE key = '$wordKey'",
    );
    // Re-admission cannot see the mastered word because its candidate key is
    // filtered before materialization.
    await importExternalPack(
      'ext.pack2',
      title: 'External 2',
      words: [_word('ext-1b', 'gamma')],
    );
    final current2 = plan(['ext.pack', 'ext.pack2'], dailyNewCount: 10);
    await repo.savePlan(
      languageCode: 'en',
      materialIds: current2.materialIds,
      dailyNewCount: 10,
    );
    expect(await repo.admitExternalWords(current2), 0);
  });

  test('does not admit mid-day after the quota is consumed', () async {
    await importExternalPack(
      'ext.pack',
      words: [_word('ext-1', 'gamma'), _word('ext-2', 'delta')],
    );
    final current = plan(['ext.pack'], dailyNewCount: 2);
    final saved = await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 2,
    );
    final savedPlan = LearningPlan(
      id: saved.id,
      languageCode: 'en',
      materialIds: saved.materialIds,
      dailyNewCount: 2,
      createdAt: _now,
      updatedAt: _now,
    );
    final localDate = FixedLearningClock(_now).localDate(_now);
    // Two new-word slots are already occupied today (any source).
    for (final key in ['occupied-1', 'occupied-2']) {
      await db.customStatement(
        "INSERT INTO daily_items (plan_id, local_date, canonical_word_key, "
        "item_type, status, learning_stage, learning_correct_count, "
        "learning_wrong_streak, learning_relearn_count, review_wrong_count, "
        "created_at) VALUES ('${saved.id}', '$localDate', '$key', 'new', "
        "'pending', 'card', 0, 0, 0, 0, 1784198400)",
      );
    }

    final admitted = await repo.admitExternalWords(savedPlan);

    expect(admitted, 0);
    expect(await db.select(db.canonicalWords).get(), isEmpty);
  });

  test('re-entering a day after completing items admits nothing', () async {
    await importExternalPack('ext.pack', words: [_word('ext-1', 'gamma')]);
    final current = plan(['ext.pack'], dailyNewCount: 1);
    final saved = await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 1,
    );
    final savedPlan = LearningPlan(
      id: saved.id,
      languageCode: 'en',
      materialIds: saved.materialIds,
      dailyNewCount: 1,
      createdAt: _now,
      updatedAt: _now,
    );
    final localDate = FixedLearningClock(_now).localDate(_now);
    await db.customStatement(
      "INSERT INTO daily_items (plan_id, local_date, canonical_word_key, "
      "item_type, status, learning_stage, learning_correct_count, "
      "learning_wrong_streak, learning_relearn_count, review_wrong_count, "
      "created_at) VALUES ('${saved.id}', '$localDate', 'done-1', 'new', "
      "'done', 'practice', 1, 0, 0, 0, 1784198400)",
    );

    expect(await repo.admitExternalWords(savedPlan), 0);
  });

  test('skips pack with missing file and admits from next pack', () async {
    await importExternalPack('ext.missing', words: [_word('m-1', 'zulu')]);
    await importExternalPack('ext.working', words: [_word('w-1', 'yankee')]);
    final files = externalDir.listSync();
    for (final entity in files) {
      if (entity is File && entity.path.endsWith('.db')) {
        // Delete the file whose content belongs to the missing pack: identify
        // by reading rowids via sqlite3 is overkill; delete all and re-create
        // the working pack's file afterwards is wrong. Instead rename both and
        // restore the working one via its registration later is complex.
      }
    }
    // Simplest deterministic approach: register which relative path belongs to
    // which pack, then delete the missing pack's file.
    final rows = await db.select(db.learningPacks).get();
    final missingRow = rows.singleWhere((row) => row.id == 'ext.missing');
    final workingRow = rows.singleWhere((row) => row.id == 'ext.working');
    for (final entity in externalDir.listSync()) {
      if (entity is File) {
        if (p.basename(entity.path) == p.basename(missingRow.relativePath!)) {
          entity.deleteSync();
        }
      }
    }

    final current = plan(['ext.missing', 'ext.working'], dailyNewCount: 10);
    await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 10,
    );
    final admitted = await repo.admitExternalWords(current);

    expect(admitted, 1);
    final headwords = (await db.select(db.canonicalWords).get())
        .map((row) => row.headword)
        .toSet();
    expect(headwords, {'yankee'});
    // The working pack's file must still exist.
    expect(
      File(p.join(externalDir.path, p.basename(workingRow.relativePath!)))
          .existsSync(),
      isTrue,
    );
  });

  test(
    'fills the quota when candidates collide with existing canonical words',
    () async {
      // An inline pack is NOT selected, so its canonical word is not in scope;
      // the candidate must be filtered against the canonical catalog instead of
      // consuming a slot and shrinking the batch.
      await repo.applyContentImport(
        ContentImportPlan.unchecked(
          LearningContentFile(
            packs: [
              _inlinePack('inline.other', [_word('inline-gamma', 'gamma')]),
            ],
          ),
        ),
      );
      await importExternalPack(
        'ext.pack',
        words: [
          _word('ext-1', 'gamma'),
          _word('ext-2', 'delta'),
          _word('ext-3', 'epsilon'),
        ],
      );
      final current = plan(['ext.pack'], dailyNewCount: 2);
      await repo.savePlan(
        languageCode: 'en',
        materialIds: current.materialIds,
        dailyNewCount: 2,
      );

      final admitted = await repo.admitExternalWords(current);

      expect(admitted, 2);
      final headwords = (await db.select(db.canonicalWords).get())
          .map((row) => row.headword)
          .toSet();
      expect(headwords, containsAll(['delta', 'epsilon']));
      // One inline source word plus the two admitted external words.
      expect((await db.select(db.sourceWords).get()).length, 3);
    },
  );

  test('does not admit duplicate identities from two external packs', () async {
    await importExternalPacks([
      LearningPack(
        id: 'ext.a',
        version: 1,
        title: 'A',
        language: const LearningLanguage(code: 'en', name: 'English'),
        words: [_word('a-1', 'gamma')],
      ),
      LearningPack(
        id: 'ext.b',
        version: 1,
        title: 'B',
        language: const LearningLanguage(code: 'en', name: 'English'),
        words: [_word('b-1', 'gamma')],
      ),
    ]);
    final current = plan(['ext.a', 'ext.b'], dailyNewCount: 10);
    await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 10,
    );

    final admitted = await repo.admitExternalWords(current);

    expect(admitted, 1);
    expect((await db.select(db.sourceWords).get()).length, 1);
    expect(await db.select(db.canonicalWords).get(), hasLength(1));
  });

  test(
    'admits empty-question external words with the full-pack distractor pool',
    () async {
      await importExternalPack(
        'ext.gen',
        words: [
          _emptyWord('ext-1', 'alpha', '甲'),
          _emptyWord('ext-2', 'beta', '乙'),
          _emptyWord('ext-3', 'gamma', '丙'),
        ],
        clearQuestions: true,
      );
      final packRow = await (db.select(db.learningPacks)
            ..where((row) => row.id.equals('ext.gen')))
          .getSingle();
      expect(packRow.questionCount, 9);

      final current = plan(['ext.gen'], dailyNewCount: 1);
      await repo.savePlan(
        languageCode: 'en',
        materialIds: current.materialIds,
        dailyNewCount: 1,
      );
      final admitted = await repo.admitExternalWords(current);
      expect(admitted, 1);

      final sourceRow = (await db.select(db.sourceWords).get()).single;
      final questions = jsonDecode(sourceRow.questionsJson) as List;
      expect(questions, hasLength(3));
      final choice = (questions.first as Map).cast<String, Object?>();
      expect(choice['options'], hasLength(3));
      expect(
        (choice['optionWords'] as List).toSet(),
        {'alpha', 'beta', 'gamma'},
      );

      final canonicalChoice = (await db.select(db.canonicalQuestions).get())
          .firstWhere((row) => row.type == 'choice');
      expect(jsonDecode(canonicalChoice.optionWordsJson), hasLength(3));
    },
  );

  test('scoped rebuild keeps unrelated canonical rows intact', () async {
    await repo.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(
          packs: [
            _inlinePack('inline.pack', [_word('inline-a', 'alpha')]),
          ],
        ),
      ),
    );
    await importExternalPack('ext.pack', words: [_word('ext-1', 'gamma')]);
    final current = plan(['inline.pack', 'ext.pack'], dailyNewCount: 10);
    await repo.savePlan(
      languageCode: 'en',
      materialIds: current.materialIds,
      dailyNewCount: 10,
    );

    await repo.admitExternalWords(current);

    final rows = await db.select(db.canonicalWords).get();
    final alpha = rows.singleWhere((row) => row.headword == 'alpha');
    expect(alpha.key, isNotEmpty);
    // The alpha canonical row kept its questions and provenance.
    final questions = await db.select(db.canonicalQuestions).get();
    expect(
      questions.where((row) => row.canonicalWordKey == alpha.key),
      hasLength(3),
    );
    final sources = await db.select(db.canonicalWordSources).get();
    expect(
      sources.where((row) => row.canonicalWordKey == alpha.key),
      hasLength(1),
    );
  });
}
