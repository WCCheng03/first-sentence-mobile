import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_content_sqlite_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_external_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
// sqlite3 is already a transitive runtime dependency of drift.
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart';
import 'package:path/path.dart' as p;

import '../../../support/learning_content_sqlite_fixtures.dart';

import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

final DateTime t0 = DateTime.utc(2026, 10, 23, 8);

LearningQuestion _question(
  String id, {
  required String stem,
  List<String> options = const [],
  List<String> answers = const ['meeting'],
  LearningQuestionType type = LearningQuestionType.choice,
  String? formKey,
}) {
  return LearningQuestion(
    id: id,
    type: type,
    formKey: formKey,
    stem: stem,
    options: type == LearningQuestionType.choice
        ? (options.isEmpty ? [answers.first, 'other'] : options)
        : const [],
    answers: answers,
  );
}

LearningWord _word({
  required String id,
  required String headword,
  String? senseKey,
  String? partOfSpeech,
  List<LearningForm>? forms,
  List<String> definitions = const ['释义'],
  List<LearningExample> examples = const [],
  List<LearningQuestion>? questions,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: senseKey ?? headword,
    partOfSpeech: partOfSpeech,
    forms: forms ?? [LearningForm(key: 'base', text: headword)],
    definitions: definitions,
    examples: examples,
    questions: questions ?? _defaultQuestions(id, headword),
  );
}

/// The smallest question set the v3 content codec accepts for one form: one
/// playable general question plus two distinct questions for the base form.
List<LearningQuestion> _defaultQuestions(String id, String headword) {
  return [
    _question(
      '$id.general',
      stem: 'Translate $headword.',
      answers: const ['a meaning'],
    ),
    _question(
      '$id.base',
      stem: 'Write the base form: ___',
      type: LearningQuestionType.fillBlank,
      formKey: 'base',
      answers: [headword],
    ),
    _question(
      '$id.base.two',
      stem: 'Spell the base form: ___',
      type: LearningQuestionType.dictation,
      formKey: 'base',
      answers: [headword],
    ),
  ];
}

LearningPack _pack(
  String id, {
  int version = 1,
  String title = 'Source',
  String languageCode = 'en',
  String? languageName,
  LearningSourceMetadata? source,
  List<LearningWord>? words,
}) {
  return LearningPack(
    id: id,
    version: version,
    title: title,
    language: LearningLanguage(
      code: languageCode,
      name: languageName ?? (languageCode == 'en' ? 'English' : languageCode),
    ),
    source: source,
    words: words ?? [_word(id: '$id.word', headword: 'meeting')],
  );
}

LearningContentFile _file(List<LearningPack> packs) =>
    LearningContentFile(packs: packs);

/// One river source used by the v3 identity tests.
///
/// The sense key is the only identity the tests vary, so the headword, domain
/// and form keys stay fixed unless a test says otherwise.
LearningPack _sensePack(
  String id, {
  required String senseKey,
  String headword = 'river',
  bool extraExample = false,
  bool includePastForm = false,
  String generalStem = 'Translate river.',
  List<String> generalAnswers = const ['river'],
  List<LearningQuestion>? questions,
}) {
  final forms = <LearningForm>[
    LearningForm(key: 'base', text: 'river'),
    if (includePastForm) LearningForm(key: 'past', text: 'rivered'),
  ];
  return LearningPack(
    id: id,
    version: 1,
    title: 'Source $id',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [
      LearningWord(
        id: '$id.word',
        headword: headword,
        senseKey: senseKey,
        definitions: const ['river'],
        examples: [
          const LearningExample(text: 'The river is wide.'),
          if (extraExample)
            const LearningExample(text: 'We crossed the river.'),
        ],
        forms: forms,
        questions:
            questions ??
            _riverQuestions(
              id,
              forms: forms,
              generalStem: generalStem,
              generalAnswers: generalAnswers,
            ),
      ),
    ],
  );
}

/// One general question plus two distinct questions per form.
List<LearningQuestion> _riverQuestions(
  String id, {
  required List<LearningForm> forms,
  String generalStem = 'Translate river.',
  List<String> generalAnswers = const ['river'],
}) {
  return [
    _question('$id.general', stem: generalStem, answers: generalAnswers),
    for (final form in forms) ...[
      _question(
        '$id.${form.key}',
        stem: 'Write the ${form.key} form: ___',
        type: LearningQuestionType.fillBlank,
        formKey: form.key,
        answers: [form.text],
      ),
      if (form.key == 'base')
        _question(
          '$id.${form.key}.two',
          stem: 'Spell the ${form.key} form: ___',
          type: LearningQuestionType.dictation,
          formKey: form.key,
          answers: [form.text],
        )
      else
        _question(
          '$id.${form.key}.two',
          stem: 'Choose the ${form.key} form.',
          type: LearningQuestionType.choice,
          options: [form.text, 'another form'],
          formKey: form.key,
          answers: [form.text],
        ),
    ],
  ];
}

String _riverKey({String senseKey = 'river-edge'}) {
  return _wordKey('river', senseKey: senseKey);
}

String _wordKey(
  String headword, {
  String languageCode = 'en',
  String? senseKey,
}) {
  return canonicalWordKey(
    languageCode: languageCode,
    headword: headword,
    senseKey: senseKey ?? headword,
  );
}

Future<void> _applyNew(
  LearningLibraryRepository repo,
  LearningPack pack,
) async {
  final preview = await repo.previewContentImport(_file([pack]));
  await repo.applyContentImport(ContentImportPlan.fromPreview(preview));
}

Future<void> _insertReview(
  AppDatabase db, {
  required String planId,
  required String wordKey,
  String id = 'review.one',
}) {
  return db
      .into(db.reviewEvents)
      .insert(
        ReviewEventRow(
          id: id,
          planId: planId,
          canonicalWordKey: wordKey,
          rating: 'Good',
          reviewedAt: t0,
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
}

void main() {
  late AppDatabase db;
  late LearningLibraryRepository repo;
  late Directory externalDir;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    externalDir = Directory.systemTemp.createTempSync(
      'langrage-repo-external-',
    );
    repo = LearningLibraryRepository(
      db,
      clock: FixedLearningClock(t0),
      externalStore: LearningLibraryExternalStore(
        db,
        directoryResolver: () async => externalDir,
      ),
    );
  });

  tearDown(() {
    db.close();
    externalDir.deleteSync(recursive: true);
  });

  group('external pack deletion', () {
    late Directory externalDir;
    late AppDatabase db;
    late LearningLibraryRepository repo;
    late LearningLibraryExternalStore store;

    setUp(() {
      externalDir = Directory.systemTemp.createTempSync(
        'langrage-external-delete-test-',
      );
      db = AppDatabase.forTesting(NativeDatabase.memory());
      store = LearningLibraryExternalStore(
        db,
        directoryResolver: () async => externalDir,
      );
      repo = LearningLibraryRepository(
        db,
        clock: FixedLearningClock(t0),
        externalStore: store,
      );
    });

    tearDown(() {
      db.close();
      externalDir.deleteSync(recursive: true);
    });

    Future<void> registerSharedPacks(List<LearningPack> packs) async {
      final bytes = await buildLearningContentSqlite(packs: packs);
      final fileName = store.externalFileName(
        packs.length == 1 ? packs.single.id : 'shared-file',
        'db',
      );
      final staged = await store.stageExternalFile(bytes, fileName: fileName);
      await db.transaction(() async {
        for (final pack in packs) {
          await store.registerPack(pack: pack, staged: staged, now: t0);
        }
      });
      await store.commitStaged(staged);
    }

    test('deletion impact does not double-count shared-file siblings', () async {
      await registerSharedPacks([
        LearningPack(
          id: 'shared.a',
          version: 1,
          title: 'A',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [_sharedWord('a.word', 'alpha')],
        ),
        LearningPack(
          id: 'shared.b',
          version: 1,
          title: 'B',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [_sharedWord('b.word', 'alpha')],
        ),
      ]);
      final current = await repo.savePlan(
        languageCode: 'en',
        materialIds: const ['shared.a', 'shared.b'],
        dailyNewCount: 10,
      );
      await repo.admitExternalWords(current);
      final key = (await db.select(db.canonicalWords).get()).single.key;
      // Simulate a prior admission where the sibling also supplied alpha.
      await db.customStatement(
        "INSERT INTO source_words (pack_id, id, sort_index, headword, "
        "sense_key, definitions_json, examples_json, forms_json, "
        "questions_json) VALUES ('shared.b', 'b.word', 0, 'alpha', 'alpha', "
        "'[\"alpha\"]', '[]', '[{\"key\":\"base\",\"text\":\"alpha\"}]', '[]')",
      );
      await db.customStatement(
        "INSERT INTO canonical_word_sources (canonical_word_key, pack_id, "
        "source_word_id) VALUES ('$key', 'shared.b', 'b.word')",
      );

      final impact = await repo.sourceDeletionImpact('shared.a');

      expect(impact.sharedExternalPackIds, ['shared.b']);
      expect(impact.sourceCount, 2);
      expect(impact.otherSourceCount, 1);
    });

    test('deletes shared file with all sibling packs', () async {
      // One shared file: build a multi-pack db via a combined registration.
      await registerSharedPacks([
        LearningPack(
          id: 'shared.a',
          version: 1,
          title: 'A',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [_sharedWord('a.word', 'alpha')],
        ),
        LearningPack(
          id: 'shared.b',
          version: 1,
          title: 'B',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [_sharedWord('b.word', 'beta')],
        ),
      ]);
      expect(await db.select(db.learningPacks).get(), hasLength(2));

      await repo.deleteSource('shared.a');

      expect(await db.select(db.learningPacks).get(), isEmpty);
      expect(await db.select(db.sourceWords).get(), isEmpty);
      expect(externalDir.listSync().whereType<File>(), isEmpty);
    });

    test('flags missing file in summaries', () async {
      await registerSharedPacks([
        LearningPack(
          id: 'lone.pack',
          version: 1,
          title: 'Lone',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [_sharedWord('lone.pack.word', 'word-lone.pack')],
        ),
      ]);
      final rows = await db.select(db.learningPacks).get();
      final file = File(
        p.join(externalDir.path, p.basename(rows.single.relativePath!)),
      );
      file.deleteSync();

      final summaries = await repo.listResourceMaterials();

      expect(summaries.single.externalFileMissing, isTrue);
    });

    test('delete keeps data when file removal fails', () async {
      await registerSharedPacks([
        LearningPack(
          id: 'lone.pack',
          version: 1,
          title: 'Lone',
          language: const LearningLanguage(code: 'en', name: 'English'),
          words: [_sharedWord('lone.pack.word', 'word-lone.pack')],
        ),
      ]);
      final failingStore = LearningLibraryExternalStore(
        db,
        directoryResolver: () async => externalDir,
      );
      final failingRepo = LearningLibraryRepository(
        db,
        clock: FixedLearningClock(t0),
        externalStore: _DeletionFailingStore(failingStore, externalDir),
      );

      await failingRepo.deleteSource('lone.pack');

      expect(await db.select(db.learningPacks).get(), isEmpty);
      expect(externalDir.listSync().whereType<File>(), isNotEmpty);
    });
  });

  group('sqlite import', () {
    late Directory externalDir;
    late AppDatabase db;
    late LearningLibraryRepository repo;

    setUp(() {
      externalDir = Directory.systemTemp.createTempSync(
        'langrage-external-test-',
      );
      db = AppDatabase.forTesting(NativeDatabase.memory());
      repo = LearningLibraryRepository(
        db,
        clock: FixedLearningClock(t0),
        externalStore: LearningLibraryExternalStore(
          db,
          directoryResolver: () async => externalDir,
        ),
      );
    });

    tearDown(() {
      db.close();
      externalDir.deleteSync(recursive: true);
    });

    Future<Uint8List> buildRawDictionaryDb({
      required String packId,
      required String title,
      required int wordCount,
      bool emptyQuestions = false,
    }) async {
      final path = p.join(externalDir.path, 'raw-$packId.db');
      final rawFile = File(path);
      if (rawFile.existsSync()) {
        rawFile.deleteSync();
      }
      final database = sqlite3.open(path);
      database.execute('''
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
      ''');
      database.execute('''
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
      ''');
      database.execute(
        "INSERT INTO learning_packs (id, version, title, description, "
        "language_code, language_name, language_native_name, content_hash, "
        "is_builtin, created_at, updated_at) VALUES ('$packId', 1, '$title', "
        "NULL, 'en', 'English', NULL, 'hash', 0, 1783036800, 1783036800)",
      );
      final statement = database.prepare(
        "INSERT INTO source_words (pack_id, id, sort_index, headword, "
        "sense_key, definitions_json, forms_json, questions_json) "
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
      );
      for (var index = 0; index < wordCount; index++) {
        final headword = 'w$index';
        final forms = '[{"key":"base","text":"$headword"}]';
        final questions = emptyQuestions
            ? '[]'
            : '[{"id":"q-$index-choice","type":"choice","stem":"s",'
                  '"options":["a","b"],"answers":["a"],"caseSensitive":false},'
                  '{"id":"q-$index-fill","type":"fill_blank","formKey":"base",'
                  '"stem":"___","answers":["$headword"],"caseSensitive":false},'
                  '{"id":"q-$index-dict","type":"dictation","formKey":"base",'
                  '"stem":"listen","answers":["$headword"],"caseSensitive":false}]';
        statement.execute([
          packId,
          'word-$index',
          index,
          headword,
          'w$index',
          emptyQuestions ? '["meaning $index"]' : '["meaning"]',
          forms,
          questions,
        ]);
      }
      statement.close();
      database.execute('PRAGMA user_version = 17');
      database.close();
      return Uint8List.fromList(File(path).readAsBytesSync());
    }

    Future<ContentImportResult> importSqlite(
      Uint8List bytes,
      String fileName, {
      Map<String, PackConflictChoice> choices = const {},
    }) async {
      final file = await decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: db.schemaVersion,
      );
      return repo.applyContentImport(
        ContentImportPlan.unchecked(file, choices: choices),
        enforceLibraryLimits: false,
      );
    }

    test('imports oversized db directly into the database', () async {
      final bytes = await buildRawDictionaryDb(
        packId: 'big.pack',
        title: 'Big',
        wordCount: 10001,
      );

      final result = await importSqlite(bytes, 'big.pack.db');

      expect(result.appliedPackIds, ['big.pack']);
      expect(await db.select(db.sourceWords).get(), hasLength(10001));
      final packs = await db.select(db.learningPacks).get();
      expect(packs.single.storageKind, isNull);
      expect(packs.single.relativePath, isNull);
      // Inline rows carry no metadata counts; summaries read live counts.
      expect(packs.single.wordCount, isNull);
      expect(packs.single.questionCount, isNull);
      final summary = (await repo.listResourceMaterials()).single;
      expect(summary.isExternal, isFalse);
      expect(summary.wordCount, 10001);
      expect(summary.questionCount, 30003);
    }, timeout: const Timeout(Duration(minutes: 3)));

    test('no-ops identical re-import', () async {
      final bytes = await buildRawDictionaryDb(
        packId: 'same.pack',
        title: 'Same',
        wordCount: 1,
      );

      final first = await importSqlite(bytes, 'same.pack.db');
      final second = await importSqlite(bytes, 'same.pack.db');

      expect(first.appliedPackIds, ['same.pack']);
      expect(second.appliedPackIds, isEmpty);
      expect(second.noOpPackIds, ['same.pack']);
    });

    test('replaces pack on changed content', () async {
      final first = await buildRawDictionaryDb(
        packId: 'change.pack',
        title: 'Old title',
        wordCount: 1,
      );
      final second = await buildRawDictionaryDb(
        packId: 'change.pack',
        title: 'New title',
        wordCount: 2,
      );

      await importSqlite(first, 'change.pack.db');
      final result = await importSqlite(
        second,
        'change.pack.db',
        choices: const {'change.pack': PackConflictChoice.replace},
      );

      expect(result.appliedPackIds, ['change.pack']);
      final packs = await db.select(db.learningPacks).get();
      expect(packs.single.title, 'New title');
      expect(packs.single.storageKind, isNull);
      expect(await db.select(db.sourceWords).get(), hasLength(2));
    });

    test('identical re-import preview has no conflicts', () async {
      final bytes = await buildRawDictionaryDb(
        packId: 'idem.pack',
        title: 'Idem',
        wordCount: 1,
      );
      await importSqlite(bytes, 'idem.pack.db');

      final file = await decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: db.schemaVersion,
      );
      final preview = await repo.previewContentImport(
        file,
        enforceLibraryLimits: false,
      );

      expect(preview.conflicts, isEmpty);
    });

    test(
      'offers the standard conflict choices for sqlite re-imports',
      () async {
        final bytes = await buildRawDictionaryDb(
          packId: 'conflict.pack',
          title: 'One',
          wordCount: 1,
        );
        await importSqlite(bytes, 'conflict.pack.db');
        final changed = await buildRawDictionaryDb(
          packId: 'conflict.pack',
          title: 'Two',
          wordCount: 2,
        );

        final file = await decodeLearningContentSqlite(
          changed,
          currentDatabaseSchemaVersion: db.schemaVersion,
        );
        final preview = await repo.previewContentImport(
          file,
          enforceLibraryLimits: false,
        );

        expect(preview.conflicts.single.allowedChoices, {
          PackConflictChoice.replace,
          PackConflictChoice.keepBoth,
          PackConflictChoice.skip,
        });
      },
    );

    test('sqlite import generates questions for empty-question rows', () async {
      final bytes = await buildRawDictionaryDb(
        packId: 'gen.pack',
        title: 'Gen',
        wordCount: 2,
        emptyQuestions: true,
      );
      final file = await decodeLearningContentSqlite(
        bytes,
        currentDatabaseSchemaVersion: db.schemaVersion,
      );
      final preview = await repo.previewContentImport(
        file,
        enforceLibraryLimits: false,
      );
      expect(preview.questionCount, 6);

      final result = await importSqlite(bytes, 'gen.pack.db');
      expect(result.appliedPackIds, ['gen.pack']);
      final choices = (await db.select(db.canonicalQuestions).get())
          .where((row) => row.type == 'choice')
          .toList();
      expect(choices, isNotEmpty);
      expect(choices.every((row) => row.optionWordsJson != '[]'), isTrue);

      final again = await importSqlite(bytes, 'gen.pack.db');
      expect(again.noOpPackIds, ['gen.pack']);
    });
  });

  test('summaries use metadata counts for external rows', () async {
    await db.customStatement(
      "INSERT INTO learning_packs (id, version, title, description, "
      "language_code, language_name, language_native_name, content_hash, "
      "is_builtin, source_kind, source_file_name, source_sha256, "
      "source_page_count, storage_kind, relative_path, word_count, "
      "question_count, created_at, updated_at) VALUES ('ext.pack', 1, "
      "'External pack', NULL, 'en', 'English', NULL, 'hash', 0, "
      "'dictionary-data', NULL, NULL, NULL, 'external_db', "
      "'external_packs/ext.db', 153, 459, 1783036800, 1783036800)",
    );

    File(p.join(externalDir.path, 'ext.db')).writeAsBytesSync(const []);

    final summaries = await repo.listResourceMaterials();

    expect(summaries, hasLength(1));
    expect(summaries.single.isExternal, isTrue);
    expect(summaries.single.wordCount, 153);
    expect(summaries.single.questionCount, 459);
    expect(summaries.single.materializedWordCount, 0);
    expect(summaries.single.externalFileMissing, isFalse);
  });

  test('findCanonicalWordsByHeadwords returns only matching rows', () async {
    await _applyNew(
      repo,
      _pack(
        'source.en',
        words: [
          _word(id: 'en.meeting', headword: 'meeting'),
          _word(id: 'en.river', headword: 'river'),
        ],
      ),
    );
    await _applyNew(
      repo,
      _pack(
        'source.zh',
        languageCode: 'zh',
        languageName: 'Chinese',
        words: [
          _word(id: 'zh.meeting', headword: '会议', senseKey: 'meeting-zh'),
        ],
      ),
    );

    final matched = await repo.findCanonicalWordsByHeadwords(
      languageCode: ' EN ',
      headwords: const [' Meeting ', 'missing'],
    );
    expect(matched, hasLength(1));
    expect(matched.single.headword, 'meeting');
    expect(matched.single.senseKey, 'meeting');

    expect(
      await repo.findCanonicalWordsByHeadwords(
        languageCode: 'zh',
        headwords: const ['meeting'],
      ),
      isEmpty,
    );
    expect(
      await repo.findCanonicalWordsByHeadwords(
        languageCode: 'en',
        headwords: const [],
      ),
      isEmpty,
    );
  });

  test('fingerprint lookup requires both SHA-256 and language', () async {
    const sha256 =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final source = LearningSourceMetadata(kind: 'txt', sha256: sha256);
    await _applyNew(
      repo,
      _pack('source.en', title: 'English source', source: source),
    );
    await _applyNew(
      repo,
      _pack(
        'source.fr',
        title: 'French source',
        languageCode: 'fr',
        source: source,
      ),
    );

    final english = await repo.findGeneratedSourcesByFingerprint(
      sha256: ' ${sha256.toUpperCase()} ',
      languageCode: ' EN ',
    );
    expect(english, hasLength(1));
    expect(english.single.packId, 'source.en');
    expect(english.single.title, 'English source');
    expect(english.single.languageCode, 'en');
    expect(english.single.createdAt, t0);

    final french = await repo.findGeneratedSourcesByFingerprint(
      sha256: sha256,
      languageCode: 'fr',
    );
    expect(french, hasLength(1));
    expect(french.single.packId, 'source.fr');
    expect(french.single.languageCode, 'fr');

    expect(
      await repo.findGeneratedSourcesByFingerprint(
        sha256: sha256,
        languageCode: 'de',
      ),
      isEmpty,
    );
  });

  test('saving materials updates the same plan ID', () async {
    await _applyNew(
      repo,
      _pack(
        'source.filters',
        words: [
          _word(id: 'meeting', headword: 'meeting'),
          _word(id: 'email', headword: 'email'),
        ],
      ),
    );

    final first = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.filters'],
      dailyNewCount: 10,
    );
    final second = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.filters'],
      dailyNewCount: 20,
    );

    expect(second.id, first.id);
    expect(second.createdAt, first.createdAt);
    expect((await repo.currentPlan())!.materialIds, ['source.filters']);
    expect(await repo.materialIdsForPlan(first.id), ['source.filters']);
  });

  test('plan validation normalizes language and enforces material and daily bounds', () async {
    await _applyNew(repo, _pack('source.filters'));

    final plan = await repo.savePlan(
      languageCode: ' EN ',
      materialIds: [' source.filters '],
      dailyNewCount: 10,
    );

    expect(plan.languageCode, 'en');
    expect(plan.materialIds, ['source.filters']);
    await expectLater(
      repo.savePlan(
        languageCode: 'en',
        materialIds: ['source.filters'],
        dailyNewCount: 0,
      ),
      throwsArgumentError,
    );
    await expectLater(
      repo.savePlan(
        languageCode: 'en',
        materialIds: const [],
        dailyNewCount: 10,
      ),
      throwsArgumentError,
    );
  });

  test(
    'a newly imported source does not join the plan automatically',
    () async {
      await _applyNew(
        repo,
        _pack(
          'source.filters',
          words: [_word(id: 'meeting', headword: 'meeting')],
        ),
      );
      await repo.savePlan(
        languageCode: 'en',
        materialIds: ['source.filters'],
        dailyNewCount: 10,
      );

      await _applyNew(
        repo,
        _pack(
          'source.meeting',
          words: [
            _word(id: 'meeting.copy', headword: 'meeting'),
            _word(id: 'travel', headword: 'travel'),
          ],
        ),
      );

      final words = await repo.matchingWords((await repo.currentPlan())!);
      expect(words.map((word) => word.headword), ['meeting']);
      expect(words.single.questions.first.stem, 'Translate meeting.');
    },
  );

  test('a plan matches every word in its selected materials', () async {
    await _applyNew(
      repo,
      _pack(
        'source.domains',
        words: [
          _word(id: 'meeting', headword: 'meeting'),
          _word(id: 'email', headword: 'email'),
          _word(id: 'apple', headword: 'apple'),
          _word(id: 'reunion', headword: 'reunion'),
        ],
      ),
    );
    await _applyNew(
      repo,
      _pack(
        'source.outside',
        words: [_word(id: 'zebra', headword: 'zebra')],
      ),
    );

    await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.domains'],
      dailyNewCount: 10,
    );

    final words = await repo.matchingWords((await repo.currentPlan())!);
    expect(words.map((word) => word.headword).toSet(), {
      'meeting',
      'email',
      'apple',
      'reunion',
    });
    expect(words.map((word) => word.headword), isNot(contains('zebra')));
  });
  test('same-ID equal-hash import is a no-op', () async {
    final pack = _pack('source.same');
    await _applyNew(repo, pack);
    final before = (await repo.listPacks()).single;

    final preview = await repo.previewContentImport(_file([pack]));
    expect(preview.conflicts, isEmpty);

    final result = await repo.applyContentImport(
      ContentImportPlan.fromPreview(preview),
    );
    expect(result.appliedPackIds, isEmpty);
    expect(result.noOpPackIds, ['source.same']);
    expect(result.skippedPackIds, isEmpty);

    final after = (await repo.listPacks()).single;
    expect(after.updatedAt, before.updatedAt);
    expect(after.contentHash, before.contentHash);
    expect(await db.select(db.sourceWords).get(), hasLength(1));
  });

  test('same-ID different hash requires an explicit replace choice', () async {
    await _applyNew(
      repo,
      _pack(
        'source.one',
        title: 'Original',
        words: [_word(id: 'old', headword: 'old')],
      ),
    );
    final changed = _pack(
      'source.one',
      version: 2,
      title: 'Replacement',
      words: [_word(id: 'new', headword: 'new')],
    );
    final preview = await repo.previewContentImport(_file([changed]));

    expect(preview.conflicts.single.hasProgress, isFalse);
    expect(preview.conflicts.single.allowedChoices, {
      PackConflictChoice.replace,
      PackConflictChoice.keepBoth,
      PackConflictChoice.skip,
    });
    await expectLater(
      repo.applyContentImport(ContentImportPlan.fromPreview(preview)),
      throwsA(isA<StateError>()),
    );
    expect((await repo.loadPack('source.one'))!.title, 'Original');

    await repo.applyContentImport(
      ContentImportPlan.fromPreview(
        preview,
        choices: {'source.one': PackConflictChoice.replace},
      ),
    );

    final loaded = (await repo.loadPack('source.one'))!;
    expect(loaded.title, 'Replacement');
    expect(loaded.words.single.headword, 'new');
    expect((await repo.currentPlan()), isNull);
  });

  test(
    'replacing a selected material with another language clears its plan join',
    () async {
      await _applyNew(repo, _pack('source.one'));
      final plan = await repo.savePlan(
        languageCode: 'en',
        materialIds: ['source.one'],
        dailyNewCount: 10,
      );

      final changed = _pack(
        'source.one',
        version: 2,
        languageCode: 'ja',
        languageName: 'Japanese',
        words: [_word(id: 'new', headword: 'new')],
      );
      final preview = await repo.previewContentImport(_file([changed]));
      await repo.applyContentImport(
        ContentImportPlan.fromPreview(
          preview,
          choices: {'source.one': PackConflictChoice.replace},
        ),
      );

      final current = (await repo.currentPlan())!;
      expect(current.id, plan.id);
      expect(current.languageCode, 'en');
      expect(current.materialIds, isEmpty);
      expect(await repo.hasValidPlanMaterials(current), isFalse);
      expect((await repo.loadPack('source.one'))!.language.code, 'ja');
    },
  );

  test(
    'reset and replace clears source progress but preserves the plan',
    () async {
      await _applyNew(repo, _pack('source.one'));
      final plan = await repo.savePlan(
        languageCode: 'en',
        materialIds: ['source.one'],
        dailyNewCount: 10,
      );
      final key = _wordKey('meeting');
      await _insertReview(db, planId: plan.id, wordKey: key);

      final changed = _pack(
        'source.one',
        version: 2,
        words: [
          _word(
            id: 'meeting',
            headword: 'meeting',
            definitions: const ['会议', '会面'],
          ),
        ],
      );
      final preview = await repo.previewContentImport(_file([changed]));
      expect(preview.conflicts.single.hasProgress, isTrue);
      expect(preview.conflicts.single.allowedChoices, {
        PackConflictChoice.resetAndReplace,
        PackConflictChoice.keepBoth,
        PackConflictChoice.skip,
      });

      await repo.applyContentImport(
        ContentImportPlan.fromPreview(
          preview,
          choices: {'source.one': PackConflictChoice.resetAndReplace},
        ),
      );

      expect((await repo.currentPlan())!.id, plan.id);
      expect(await repo.historyForCanonicalWord(key), isEmpty);
      expect((await repo.matchingWords(plan)).single.definitions, ['会议', '会面']);
    },
  );

  test(
    'reset and replace clears shared canonical progress from another source',
    () async {
      await _applyNew(
        repo,
        _pack(
          'source.one',
          words: [
            _word(
              id: 'meeting.one',
              headword: 'meeting',
              definitions: const ['会议'],
            ),
          ],
        ),
      );
      await _applyNew(
        repo,
        _pack(
          'source.two',
          words: [
            _word(
              id: 'meeting.two',
              headword: 'meeting',
              definitions: const ['会面'],
            ),
          ],
        ),
      );
      final plan = await repo.savePlan(
        languageCode: 'en',
        materialIds: ['source.one', 'source.two'],
        dailyNewCount: 10,
      );
      final key = _wordKey('meeting');
      await _insertReview(db, planId: plan.id, wordKey: key);
      expect((await repo.matchingWords(plan)).single.sources, hasLength(2));

      final changed = _pack(
        'source.one',
        version: 2,
        words: [
          _word(
            id: 'replacement',
            headword: 'replacement',
            definitions: const ['替换词'],
          ),
        ],
      );
      final preview = await repo.previewContentImport(_file([changed]));
      expect(preview.conflicts.single.hasProgress, isTrue);

      await repo.applyContentImport(
        ContentImportPlan.fromPreview(
          preview,
          choices: {'source.one': PackConflictChoice.resetAndReplace},
        ),
      );

      expect((await repo.currentPlan())!.id, plan.id);
      expect(await repo.historyForCanonicalWord(key), isEmpty);
      final word = (await repo.matchingWords(plan))
          .singleWhere((candidate) => candidate.key == key);
      expect(word.definitions, ['会面']);
      expect(word.sources.single.packId, 'source.two');
    },
  );

  test('keeping both imports a copy and merges canonical provenance', () async {
    await _applyNew(
      repo,
      _pack(
        'source.one',
        title: 'Original',
        words: [
          _word(id: 'meeting', headword: 'meeting', definitions: const ['会议']),
        ],
      ),
    );
    final changed = _pack(
      'source.one',
      version: 2,
      title: 'Imported copy',
      words: [
        _word(id: 'meeting', headword: 'meeting', definitions: const ['会面']),
      ],
    );
    final preview = await repo.previewContentImport(_file([changed]));

    await repo.applyContentImport(
      ContentImportPlan.fromPreview(
        preview,
        choices: {'source.one': PackConflictChoice.keepBoth},
      ),
    );

    final packs = await repo.listPacks();
    expect(packs, hasLength(2));
    expect((await repo.loadPack('source.one'))!.title, 'Original');
    final copy = packs.singleWhere((pack) => pack.id != 'source.one');
    expect(copy.title, 'Imported copy');

    final copyId = (await repo.listPacks())
        .singleWhere((pack) => pack.id != 'source.one')
        .id;
    await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.one', copyId],
      dailyNewCount: 10,
    );
    final word = (await repo.matchingWords((await repo.currentPlan())!)).single;
    expect(word.definitions, ['会议', '会面']);
    expect(word.sources, hasLength(2));
  });

  test('skipping a conflicting source performs no writes', () async {
    final original = _pack('source.one', title: 'Original');
    await _applyNew(repo, original);
    final before = (await repo.listPacks()).single;
    final preview = await repo.previewContentImport(
      _file([_pack('source.one', version: 2, title: 'Skipped')]),
    );

    final result = await repo.applyContentImport(
      ContentImportPlan.fromPreview(
        preview,
        choices: {'source.one': PackConflictChoice.skip},
      ),
    );
    expect(result.appliedPackIds, isEmpty);
    expect(result.noOpPackIds, isEmpty);
    expect(result.skippedPackIds, ['source.one']);

    final after = (await repo.listPacks()).single;
    expect(after.title, 'Original');
    expect(after.updatedAt, before.updatedAt);
    expect(
      (await repo.loadPack('source.one'))!.words.single.headword,
      'meeting',
    );
  });

  test('unresolved conflicts roll back the entire import', () async {
    await _applyNew(repo, _pack('source.one', title: 'Original'));
    final preview = await repo.previewContentImport(
      _file([
        _pack('source.one', version: 2, title: 'Changed'),
        _pack('source.two', title: 'New source'),
      ]),
    );

    await expectLater(
      repo.applyContentImport(ContentImportPlan.fromPreview(preview)),
      throwsA(isA<StateError>()),
    );

    expect((await repo.listPacks()).map((pack) => pack.id), ['source.one']);
  });

  test(
    'deleting a source preserves the plan filters and hidden history',
    () async {
      await _applyNew(repo, _pack('source.one'));
      final plan = await repo.savePlan(
        languageCode: 'en',
        materialIds: ['source.one'],
        dailyNewCount: 10,
      );
      final key = _wordKey('meeting');
      await _insertReview(db, planId: plan.id, wordKey: key);

      final before = (await repo.currentPlan())!;
      await repo.deleteSource('source.one');

      final after = (await repo.currentPlan())!;
      expect(after.id, before.id);
      expect(after.languageCode, before.languageCode);
      expect(after.materialIds, isEmpty);
      expect(await repo.matchingWords(after), isEmpty);
      expect(await repo.historyForCanonicalWord(key), isNotEmpty);
      expect(await db.select(db.canonicalWords).get(), isEmpty);
    },
  );

  test('source deletion impact counts shared and plan-matched words', () async {
    await _applyNew(
      repo,
      _pack(
        'source.one',
        words: [
          _word(id: 'meeting.one', headword: 'meeting'),
          _word(id: 'hello.one', headword: 'hello'),
        ],
      ),
    );
    await _applyNew(
      repo,
      _pack(
        'source.two',
        words: [_word(id: 'meeting.two', headword: 'meeting')],
      ),
    );
    await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.one', 'source.two'],
      dailyNewCount: 10,
    );

    final impact = await repo.sourceDeletionImpact('source.one');

    expect(impact.sourceCount, 2);
    expect(impact.otherSourceCount, 1);
    expect(impact.canonicalWordCount, 2);
    expect(impact.sharedWordCount, 1);
    expect(impact.exclusiveWordCount, 1);
    expect(impact.hasCurrentPlan, isTrue);
    expect(impact.matchingWordCount, 2);
    expect(impact.matchingWordsRetained, 1);
    expect(impact.matchingWordsRemoved, 1);
  });

  test('source deletion impact keeps shared words in the plan', () async {
    await _applyNew(
      repo,
      _pack(
        'source.one',
        words: [
          _word(id: 'meeting.one', headword: 'meeting'),
          _word(id: 'hello.one', headword: 'hello'),
        ],
      ),
    );
    await _applyNew(
      repo,
      _pack(
        'source.two',
        words: [_word(id: 'meeting.two', headword: 'meeting')],
      ),
    );
    await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.one', 'source.two'],
      dailyNewCount: 10,
    );

    final impact = await repo.sourceDeletionImpact('source.one');

    expect(impact.sharedWordCount, 1);
    expect(impact.matchingWordCount, 2);
    expect(impact.matchingWordsRetained, 1);
    expect(impact.matchingWordsRemoved, 1);

    await repo.deleteSource('source.one');
    final plan = (await repo.currentPlan())!;
    expect((await repo.matchingWords(plan)).single.headword, 'meeting');
  });

  test('deleting one source rebuilds the merged canonical word', () async {
    await _applyNew(
      repo,
      _pack(
        'source.one',
        words: [
          _word(id: 'meeting', headword: 'meeting', definitions: const ['会议']),
        ],
      ),
    );
    await _applyNew(
      repo,
      _pack(
        'source.two',
        words: [
          _word(id: 'meeting', headword: 'meeting', definitions: const ['会面']),
        ],
      ),
    );

    final plan = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.one', 'source.two'],
      dailyNewCount: 10,
    );
    expect((await repo.matchingWords(plan)).single.sources, hasLength(2));

    await repo.deleteSource('source.one');

    final word = (await repo.matchingWords(plan)).single;
    expect(word.definitions, ['会面']);
    expect(word.sources.single.packId, 'source.two');
  });

  test('built-in sources can be deleted and stay dismissed', () async {
    final sample = _pack(builtinSamplePackId, title: 'Sample');
    await repo.ensureBuiltinSample(samplePack: sample);

    await repo.deleteSource(builtinSamplePackId);

    expect(await repo.listPacks(), isEmpty);
    expect(
      await repo.dismissedBundledResourceIds(),
      contains(builtinSamplePackId),
    );
  });

  test('keeping both the built-in sample creates an editable copy', () async {
    final original = _pack(builtinSamplePackId, title: 'Sample');
    await repo.ensureBuiltinSample(samplePack: original);
    await _applyNew(repo, _pack('source.user', title: 'User source'));

    final preview = await repo.previewContentImport(
      _file([_pack(builtinSamplePackId, version: 2, title: 'Sample update')]),
    );
    await repo.applyContentImport(
      ContentImportPlan.fromPreview(
        preview,
        choices: {builtinSamplePackId: PackConflictChoice.keepBoth},
      ),
    );

    final packs = await repo.listPacks();
    expect(packs, hasLength(3));
    final copy = packs.singleWhere(
      (pack) => pack.id != builtinSamplePackId && pack.id != 'source.user',
    );
    expect(packs.map((pack) => pack.id), [
      builtinSamplePackId,
      'source.user',
      copy.id,
    ]);
    expect(packs.first.isBuiltin, isTrue);
    expect(copy.isBuiltin, isFalse);

    await repo.deleteSource(copy.id);

    expect((await repo.listPacks()).map((pack) => pack.id), [
      builtinSamplePackId,
      'source.user',
    ]);
  });
  test('loadPack restores source content and computed metadata', () async {
    final pack = _pack(
      'source.rich',
      version: 3,
      title: 'Rich source',
      words: [
        _word(
          id: 'rich.word',
          headword: 'study',
          definitions: const ['学习', '研究'],
          questions: [
            _question(
              'rich.general',
              stem: 'Translate study.',
              answers: const ['学习'],
            ),
            LearningQuestion(
              id: 'rich.choice',
              type: LearningQuestionType.choice,
              stem: 'Choose the meaning.',
              options: const ['学习', '旅行'],
              answers: const ['学习'],
              explanation: '学习 is correct.',
            ),
            _question(
              'rich.base',
              stem: 'Write the base form: ___',
              type: LearningQuestionType.fillBlank,
              formKey: 'base',
              answers: const ['study'],
            ),
            _question(
              'rich.base.two',
              stem: 'Spell the base form: ___',
              type: LearningQuestionType.dictation,
              formKey: 'base',
              answers: const ['study'],
            ),
          ],
        ),
      ],
    );
    await _applyNew(repo, pack);

    final loaded = (await repo.loadPack('source.rich'))!;
    expect(loaded.title, 'Rich source');
    expect(loaded.version, 3);
    expect(loaded.contentHash, isNotEmpty);
    expect(loaded.words.single.definitions, ['学习', '研究']);
    expect(loaded.words.single.senseKey, 'study');
    expect(
      loaded.words.single.questions
          .singleWhere((question) => question.id == 'rich.choice')
          .options,
      ['学习', '旅行'],
    );

    final summary = (await repo.listPacks()).single;
    expect(summary.wordCount, 1);
    expect(summary.questionCount, 4);
    expect(summary.isBuiltin, isFalse);
  });
  test('saving plan persists language and selected materials', () async {
    await _applyNew(repo, _pack('p1'));

    final plan = await repo.savePlan(
      languageCode: ' en ',
      materialIds: ['p1'],
      dailyNewCount: 10,
    );

    expect(plan.languageCode, 'en');
    expect(plan.materialIds, ['p1']);
    expect(plan.dailyNewCount, 10);
    expect(await repo.currentPlan(), isNotNull);
  });

  test('same sense from two packs keeps one card and progress', () async {
    await _applyNew(repo, _sensePack('p1', senseKey: 'river-edge'));
    final plan = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['p1'],
      dailyNewCount: 10,
    );
    final key = _riverKey();
    await _insertReview(db, planId: plan.id, wordKey: key);

    await _applyNew(
      repo,
      _sensePack('p2', senseKey: 'river-edge', extraExample: true),
    );

    final scoped = (await repo.matchingWords(plan)).single;
    expect(scoped.key, key);
    expect(scoped.sources.map((source) => source.packId), ['p1']);
    final global = (await repo.findCanonicalWordsByKeys([key])).single;
    expect(global.sources.map((source) => source.packId).toSet(), {'p1', 'p2'});
    expect(await repo.historyForCanonicalWord(key), isNotEmpty);
  });

  test(
    'matching words project only the plan selected source content',
    () async {
      final aForms = const [LearningForm(key: 'base', text: 'bank')];
      final bForms = const [
        LearningForm(key: 'base', text: 'bank'),
        LearningForm(key: 'b_only', text: 'banked'),
      ];
      await _applyNew(
        repo,
        _pack(
          'pack.a',
          words: [
            _word(
              id: 'bank.a',
              headword: 'bank',
              senseKey: 'financial-institution',
              partOfSpeech: 'noun',
              forms: aForms,
              definitions: const ['n.银行'],
              examples: const [LearningExample(text: 'A example')],
              questions: _riverQuestions(
                'a',
                forms: aForms,
                generalStem: 'A question',
                generalAnswers: const ['A meaning'],
              ),
            ),
          ],
        ),
      );
      await _applyNew(
        repo,
        _pack(
          'pack.b',
          words: [
            _word(
              id: 'bank.b',
              headword: 'bank',
              senseKey: 'financial-institution',
              partOfSpeech: 'noun',
              forms: bForms,
              definitions: const ['n.银行（金融机构）'],
              examples: const [LearningExample(text: 'B example')],
              questions: _riverQuestions(
                'b',
                forms: bForms,
                generalStem: 'B question',
                generalAnswers: const ['B meaning'],
              ),
            ),
          ],
        ),
      );
      final plan = await repo.savePlan(
        languageCode: 'en',
        materialIds: ['pack.a'],
        dailyNewCount: 10,
      );

      final word = (await repo.matchingWords(plan)).single;

      expect(word.definitions, ['n.银行']);
      expect(word.examples.map((example) => example.text), ['A example']);
      expect(word.forms.map((form) => form.key), ['base']);
      expect(word.questions.map((question) => question.stem), [
        'A question',
        'Write the base form: ___',
        'Spell the base form: ___',
      ]);
    },
  );

  test(
    'renamed sense key requires explicit reset when progress exists',
    () async {
      await _applyNew(repo, _sensePack('p1', senseKey: 'river-edge'));
      final plan = await repo.savePlan(
        languageCode: 'en',
        materialIds: ['p1'],
        dailyNewCount: 10,
      );
      await _insertReview(db, planId: plan.id, wordKey: _riverKey());

      final preview = await repo.previewContentImport(
        _file([_sensePack('p1', senseKey: 'river-bank')]),
      );

      expect(preview.keyChangeImpacts, hasLength(1));
      expect(preview.keyChangeImpacts.single.packId, 'p1');
      expect(preview.keyChangeImpacts.single.canonicalWordKey, _riverKey());
      expect(preview.keyChangeImpacts.single.hasProgress, isTrue);
      expect(
        preview.keyChangeImpacts.single.affectedQuestionKeys,
        hasLength(3),
      );
      expect(preview.conflictFor('p1')!.allowedChoices, {
        PackConflictChoice.resetAndReplace,
        PackConflictChoice.keepBoth,
        PackConflictChoice.skip,
      });
    },
  );

  test('apply rejects replace for a renamed sense and keeps the progress', () async {
    await _applyNew(repo, _sensePack('p1', senseKey: 'river-edge'));
    final plan = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['p1'],
      dailyNewCount: 10,
    );
    final key = _riverKey();
    await _insertReview(db, planId: plan.id, wordKey: key);

    // The preview must agree that replace is not on the menu, and apply must
    // enforce the same rule instead of trusting a hand-built plan.
    final preview = await repo.previewContentImport(
      _file([_sensePack('p1', senseKey: 'river-bank')]),
    );
    expect(
      preview.conflictFor('p1')!.allowedChoices,
      isNot(contains(PackConflictChoice.replace)),
    );

    await expectLater(
      repo.applyContentImport(
        ContentImportPlan.unchecked(
          _file([_sensePack('p1', senseKey: 'river-bank')]),
          choices: const {'p1': PackConflictChoice.replace},
        ),
      ),
      throwsA(isA<StateError>()),
    );

    // Nothing was written: the old sense, its source and its progress survive.
    expect((await repo.loadPack('p1'))!.words.single.senseKey, 'river-edge');
    expect(await db.select(db.sourceWords).get(), hasLength(1));
    expect((await repo.matchingWords(plan)).single.key, key);
    expect(await repo.historyForCanonicalWord(key), isNotEmpty);
    expect(await db.select(db.canonicalWords).get(), hasLength(1));
  });

  test('a plain text edit is not reported as a key change', () async {
    await _applyNew(repo, _sensePack('p1', senseKey: 'river-edge'));

    final preview = await repo.previewContentImport(
      _file([
        _sensePack(
          'p1',
          senseKey: 'river-edge',
          generalStem: 'What does river mean?',
          generalAnswers: const ['a stream of water'],
        ),
      ]),
    );

    expect(preview.conflictFor('p1')!.hasProgress, isFalse);
    expect(preview.keyChangeImpacts, isEmpty);
    expect(
      preview.conflictFor('p1')!.allowedChoices,
      contains(PackConflictChoice.replace),
    );
  });

  test('a removed form key is reported as a key change', () async {
    await _applyNew(
      repo,
      _sensePack('p1', senseKey: 'river-edge', includePastForm: true),
    );

    final preview = await repo.previewContentImport(
      _file([_sensePack('p1', senseKey: 'river-edge')]),
    );

    expect(preview.keyChangeImpacts, hasLength(1));
    expect(preview.keyChangeImpacts.single.canonicalWordKey, _riverKey());
    expect(preview.keyChangeImpacts.single.hasProgress, isFalse);
    expect(preview.keyChangeImpacts.single.affectedQuestionKeys, hasLength(2));
    expect(preview.conflictFor('p1')!.allowedChoices, {
      PackConflictChoice.replace,
      PackConflictChoice.keepBoth,
      PackConflictChoice.skip,
    });
  });

  test('deleting one source keeps shared card and progress', () async {
    await _applyNew(repo, _sensePack('p1', senseKey: 'river-edge'));
    await _applyNew(repo, _sensePack('p2', senseKey: 'river-edge'));
    final plan = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['p1', 'p2'],
      dailyNewCount: 10,
    );
    final key = _riverKey();
    await _insertReview(db, planId: plan.id, wordKey: key);

    await repo.deleteSource('p1');

    expect((await repo.matchingWords(plan)).single.key, key);
    expect((await repo.matchingWords(plan)).single.sources, hasLength(1));
    expect(await repo.historyForCanonicalWord(key), isNotEmpty);
  });
  test('two materials sharing a sense produce one canonical word', () async {
    await _applyNew(
      repo,
      _pack(
        'pack.a',
        words: [_word(id: 'bank.a', headword: 'bank')],
      ),
    );
    await _applyNew(
      repo,
      _pack(
        'pack.b',
        words: [_word(id: 'bank.b', headword: 'bank')],
      ),
    );
    final plan = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['pack.a', 'pack.b'],
      dailyNewCount: 10,
    );

    final words = await repo.matchingWords(plan);
    expect(words.where((word) => word.headword == 'bank'), hasLength(1));
    expect(words.single.sources.map((source) => source.packId).toSet(), {
      'pack.a',
      'pack.b',
    });
    expect(
      (await repo.listResourceMaterials()).map((material) => material.id),
      containsAll(['pack.a', 'pack.b']),
    );
    expect(await repo.materialIdsForPlan(plan.id), ['pack.a', 'pack.b']);
  });

  test(
    'matching words keep global headword then canonical-key order',
    () async {
      await _applyNew(
        repo,
        _pack(
          'pack.a',
          words: [
            _word(id: 'zoo.a', headword: 'zoo'),
            _word(id: 'apple.a', headword: 'apple'),
          ],
        ),
      );
      await _applyNew(
        repo,
        _pack(
          'pack.b',
          words: [
            _word(id: 'apple.b', headword: 'apple', senseKey: 'apple-fruit'),
          ],
        ),
      );
      final plan = await repo.savePlan(
        languageCode: 'en',
        materialIds: ['pack.b', 'pack.a'],
        dailyNewCount: 10,
      );

      expect(
        (await repo.matchingWords(plan)).map((word) => word.key),
        orderedEquals([
          _wordKey('apple', senseKey: 'apple'),
          _wordKey('apple', senseKey: 'apple-fruit'),
          _wordKey('zoo', senseKey: 'zoo'),
        ]),
      );
    },
  );

  test('saving a plan rejects empty and foreign-language materials', () async {
    await _applyNew(
      repo,
      _pack(
        'pack.en',
        words: [_word(id: 'meeting', headword: 'meeting')],
      ),
    );
    await _applyNew(
      repo,
      _pack(
        'pack.fr',
        languageCode: 'fr',
        words: [_word(id: 'voyage', headword: 'voyage')],
      ),
    );

    await expectLater(
      repo.savePlan(
        languageCode: 'en',
        materialIds: const [],
        dailyNewCount: 10,
      ),
      throwsArgumentError,
    );
    await expectLater(
      repo.savePlan(
        languageCode: 'en',
        materialIds: ['pack.en', 'pack.fr'],
        dailyNewCount: 10,
      ),
      throwsArgumentError,
    );
    expect(await repo.currentPlan(), isNull);
  });

  test('a canonical word without remaining sources leaves matchingWords but keeps history', () async {
    await _applyNew(
      repo,
      _pack(
        'pack.a',
        words: [_word(id: 'bank.a', headword: 'bank')],
      ),
    );
    final plan = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['pack.a'],
      dailyNewCount: 10,
    );
    final key = _wordKey('bank');
    await _insertReview(db, planId: plan.id, wordKey: key);
    await db
        .into(db.attempts)
        .insert(
          AttemptRow(
            id: 'attempt.one',
            planId: plan.id,
            canonicalWordKey: key,
            canonicalQuestionKey: 'bank.a.general',
            answeredAt: t0,
            answerJson: '{"text":"bank"}',
            correct: true,
          ),
        );

    // Drop every provenance row so the canonical word has no remaining
    // source while its review and attempt history rows survive.
    await (db.delete(
      db.canonicalWordSources,
    )..where((row) => row.packId.equals('pack.a'))).go();

    expect(await repo.matchingWords(plan), isEmpty);
    expect(await repo.historyForCanonicalWord(key), isNotEmpty);
  });

  test('matchingWords excludes globally mastered words', () async {
    await _applyNew(
      repo,
      _pack(
        'source.mastered',
        words: [
          _word(id: 'en.meeting', headword: 'meeting'),
          _word(id: 'en.river', headword: 'river'),
        ],
      ),
    );
    final plan = await repo.savePlan(
      languageCode: 'en',
      materialIds: ['source.mastered'],
      dailyNewCount: 10,
    );
    expect((await repo.matchingWords(plan)), hasLength(2));

    final meetingKey = canonicalWordKey(
      languageCode: 'en',
      headword: 'meeting',
      senseKey: 'meeting',
    );
    await MasteredWordStore(db).markMastered(
      canonicalWordKey: meetingKey,
      languageCode: 'en',
      masteredAt: t0,
    );

    final matched = await repo.matchingWords(plan);
    expect(matched, hasLength(1));
    expect(matched.single.headword, 'river');
  });

  test(
    'imports empty-question words with generated questions and stable hash',
    () async {
      final pack = _pack(
        'source.generated',
        words: [
          _word(
            id: 'gen.alpha',
            headword: 'alpha',
            definitions: const ['甲'],
            questions: const [],
          ),
          _word(
            id: 'gen.beta',
            headword: 'beta',
            definitions: const ['乙'],
            questions: const [],
          ),
        ],
      );
      final originalHash = validateLearningContentFile(_file([pack]))
          .packs
          .single
          .contentHash;
      final preview = await repo.previewContentImport(_file([pack]));
      expect(preview.questionCount, 6);
      expect(preview.questionCountForPack(pack), 6);
      expect(preview.wordsWithoutStudyQuestions, 0);

      await repo.applyContentImport(ContentImportPlan.fromPreview(preview));

      final packRow = await (db.select(
        db.learningPacks,
      )..where((row) => row.id.equals('source.generated'))).getSingle();
      expect(packRow.contentHash, originalHash);
      final wordRows = await (db.select(
        db.sourceWords,
      )..where((row) => row.packId.equals('source.generated'))).get();
      expect(wordRows, hasLength(2));
      for (final row in wordRows) {
        final questions = jsonDecode(row.questionsJson) as List;
        expect(questions, hasLength(3));
        final choice = (questions.first as Map).cast<String, Object?>();
        expect(choice['optionWords'], hasLength(2));
      }
      final canonicalQuestions = await db.select(db.canonicalQuestions).get();
      final choiceRows = canonicalQuestions
          .where((row) => row.type == 'choice')
          .toList();
      expect(choiceRows, isNotEmpty);
      expect(choiceRows.every((row) => row.optionWordsJson != '[]'), isTrue);

      final again = await repo.previewContentImport(_file([pack]));
      expect(again.conflicts, isEmpty);
      final result = await repo.applyContentImport(
        ContentImportPlan.fromPreview(again),
      );
      expect(result.noOpPackIds, ['source.generated']);
    },
  );

  test(
    'stores the validated hash for empty-question packs with source metadata',
    () async {
      const source = LearningSourceMetadata(
        kind: 'dictionary-data',
        fileName: 'word.csv',
      );
      final pack = _pack(
        'source.meta',
        source: source,
        words: [
          _word(
            id: 'gen.alpha',
            headword: 'alpha',
            definitions: const ['甲'],
            questions: const [],
          ),
          _word(
            id: 'gen.beta',
            headword: 'beta',
            definitions: const ['乙'],
            questions: const [],
          ),
        ],
      );
      final originalHash = validateLearningContentFile(_file([pack]))
          .packs
          .single
          .contentHash;

      await _applyNew(repo, pack);

      final row = await (db.select(
        db.learningPacks,
      )..where((row) => row.id.equals('source.meta'))).getSingle();
      expect(row.contentHash, originalHash);
      expect(row.sourceKind, 'dictionary-data');
      expect(row.sourceFileName, 'word.csv');

      final again = await repo.previewContentImport(_file([pack]));
      expect(again.conflicts, isEmpty);
      final result = await repo.applyContentImport(
        ContentImportPlan.fromPreview(again),
      );
      expect(result.noOpPackIds, ['source.meta']);
    },
  );

  test(
    'replace and keepBoth with source metadata keep the pre-generation hash',
    () async {
      const source = LearningSourceMetadata(
        kind: 'dictionary-data',
        fileName: 'word.csv',
      );
      final original = _pack(
        'source.meta',
        source: source,
        words: [
          _word(
            id: 'gen.alpha',
            headword: 'alpha',
            definitions: const ['甲'],
            questions: const [],
          ),
        ],
      );
      await _applyNew(repo, original);

      final changed = _pack(
        'source.meta',
        version: 2,
        title: 'Changed',
        source: source,
        words: [
          _word(
            id: 'gen.alpha',
            headword: 'alpha',
            definitions: const ['甲改'],
            questions: const [],
          ),
          _word(
            id: 'gen.beta',
            headword: 'beta',
            definitions: const ['乙'],
            questions: const [],
          ),
        ],
      );
      final changedHash = validateLearningContentFile(_file([changed]))
          .packs
          .single
          .contentHash;
      final replacePreview = await repo.previewContentImport(_file([changed]));
      expect(
        replacePreview.conflicts.single.allowedChoices,
        contains(PackConflictChoice.replace),
      );
      await repo.applyContentImport(
        ContentImportPlan.fromPreview(
          replacePreview,
          choices: {'source.meta': PackConflictChoice.replace},
        ),
      );
      final replacedRow = await (db.select(
        db.learningPacks,
      )..where((row) => row.id.equals('source.meta'))).getSingle();
      expect(replacedRow.contentHash, changedHash);

      final replacedAgain = await repo.previewContentImport(_file([changed]));
      expect(replacedAgain.conflicts, isEmpty);
      final replacedResult = await repo.applyContentImport(
        ContentImportPlan.fromPreview(replacedAgain),
      );
      expect(replacedResult.noOpPackIds, ['source.meta']);

      final copied = _pack(
        'source.meta',
        version: 3,
        title: 'Copied',
        source: source,
        words: [
          _word(
            id: 'gen.alpha',
            headword: 'alpha',
            definitions: const ['甲再改'],
            questions: const [],
          ),
          _word(
            id: 'gen.beta',
            headword: 'beta',
            definitions: const ['乙'],
            questions: const [],
          ),
        ],
      );
      const copyId = 'source.meta.copy';
      final expectedCopyHash = validateLearningContentFile(
        _file([
          _pack(
            copyId,
            version: 3,
            title: 'Copied',
            source: source,
            words: copied.words,
          ),
        ]),
      ).packs.single.contentHash;
      final copyPreview = await repo.previewContentImport(_file([copied]));
      await repo.applyContentImport(
        ContentImportPlan.fromPreview(
          copyPreview,
          choices: {'source.meta': PackConflictChoice.keepBoth},
        ),
      );

      final copyRow = await (db.select(
        db.learningPacks,
      )..where((row) => row.id.equals(copyId))).getSingle();
      expect(copyRow.contentHash, expectedCopyHash);
      expect(copyRow.sourceKind, 'dictionary-data');
      expect(copyRow.sourceFileName, 'word.csv');
      final copyWords = await (db.select(
        db.sourceWords,
      )..where((row) => row.packId.equals(copyId))).get();
      expect(copyWords, hasLength(2));
      expect(
        copyWords.every(
          (row) => (jsonDecode(row.questionsJson) as List).length == 3,
        ),
        isTrue,
      );
      final originalRow = await (db.select(
        db.learningPacks,
      )..where((row) => row.id.equals('source.meta'))).getSingle();
      expect(originalRow.contentHash, changedHash);
    },
  );

  test(
    'imports a larger empty-question pack through background generation',
    () async {
      final pack = _pack(
        'source.large',
        words: [
          for (var index = 0; index < 150; index++)
            _word(
              id: 'gen.$index',
              headword: 'word$index',
              senseKey: 'word$index',
              definitions: ['释义$index'],
              questions: const [],
            ),
        ],
      );
      final originalHash = validateLearningContentFile(_file([pack]))
          .packs
          .single
          .contentHash;
      final preview = await repo.previewContentImport(_file([pack]));
      expect(preview.questionCount, 450);

      final result = await repo.applyContentImport(
        ContentImportPlan.fromPreview(preview),
      );
      expect(result.appliedPackIds, ['source.large']);
      final row = await (db.select(
        db.learningPacks,
      )..where((row) => row.id.equals('source.large'))).getSingle();
      expect(row.contentHash, originalHash);
      final rows = await (db.select(
        db.sourceWords,
      )..where((row) => row.packId.equals('source.large'))).get();
      expect(rows, hasLength(150));
      expect(
        rows.every(
          (row) => (jsonDecode(row.questionsJson) as List).length == 3,
        ),
        isTrue,
      );
      expect(await db.select(db.canonicalQuestions).get(), hasLength(450));

      final again = await repo.previewContentImport(_file([pack]));
      expect(again.conflicts, isEmpty);
      final againResult = await repo.applyContentImport(
        ContentImportPlan.fromPreview(again),
      );
      expect(againResult.noOpPackIds, ['source.large']);
    },
  );

  test(
    'built-in sample with empty questions generates and stays idempotent',
    () async {
      final pack = _pack(
        builtinSamplePackId,
        words: [
          _word(
            id: 'gen.alpha',
            headword: 'alpha',
            definitions: const ['甲'],
            questions: const [],
          ),
          _word(
            id: 'gen.beta',
            headword: 'beta',
            definitions: const ['乙'],
            questions: const [],
          ),
        ],
      );
      final originalHash = validateLearningContentFile(
        LearningContentFile(packs: [pack]),
      ).packs.single.contentHash;
      await repo.ensureBuiltinSamples(samplePacks: [pack]);

      final row = await (db.select(
        db.learningPacks,
      )..where((row) => row.id.equals(builtinSamplePackId))).getSingle();
      expect(row.contentHash, originalHash);
      final rows = await db.select(db.sourceWords).get();
      expect(rows, hasLength(2));
      expect(
        rows.every(
          (row) => (jsonDecode(row.questionsJson) as List).length == 3,
        ),
        isTrue,
      );
      final before = rows.map((row) => row.questionsJson).toList();
      await repo.ensureBuiltinSamples(samplePacks: [pack]);
      expect(
        (await db.select(db.sourceWords).get())
            .map((row) => row.questionsJson)
            .toList(),
        before,
      );
    },
  );
}

class _DeletionFailingStore implements LearningLibraryExternalStore {
  _DeletionFailingStore(this._inner, this._directory);

  final LearningLibraryExternalStore _inner;
  final Directory _directory;

  @override
  Future<String?> commitStaged(StagedExternalFile staged) =>
      _inner.commitStaged(staged);

  @override
  Future<void> discardStaged(StagedExternalFile staged) =>
      _inner.discardStaged(staged);

  @override
  Future<void> deleteExternalFile(String relativePath) async {
    throw const FileSystemException('locked');
  }

  @override
  Future<bool> externalFileExists(String relativePath) =>
      _inner.externalFileExists(relativePath);

  @override
  Future<Set<String>> missingExternalFiles(Iterable<String> relativePaths) =>
      _inner.missingExternalFiles(relativePaths);

  @override
  Future<void> restoreBackup(String? backupPath, StagedExternalFile staged) =>
      _inner.restoreBackup(backupPath, staged);

  @override
  ExternalPackDirectoryResolver get directoryResolver =>
      () async => _directory;

  @override
  String externalFileName(String identity, String extension) =>
      _inner.externalFileName(identity, extension);

  @override
  Future<void> registerPack({
    required LearningPack pack,
    required StagedExternalFile staged,
    required DateTime now,
    LearningPackRow? existing,
  }) => _inner.registerPack(
    pack: pack,
    staged: staged,
    now: now,
    existing: existing,
  );

  @override
  Future<StagedExternalFile> stageExternalFile(
    Uint8List bytes, {
    required String fileName,
  }) => _inner.stageExternalFile(bytes, fileName: fileName);
}

LearningWord _sharedWord(String id, String headword) {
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
        stem: 'Choose.',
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
        stem: 'Listen.',
        answers: [headword],
      ),
    ],
  );
}
