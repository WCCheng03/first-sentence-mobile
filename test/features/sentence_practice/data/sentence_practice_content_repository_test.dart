import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_content_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_content_resolver.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

final DateTime _now = DateTime.utc(2026, 12, 7, 9);
const String _packId = 'pack.en';
const String _planId = 'plan.en';

void main() {
  late AppDatabase db;
  late DatabaseSentencePracticeCandidateReader reader;
  late SentencePracticeContentResolver resolver;
  var closed = false;

  setUp(() async {
    closed = false;
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await _insertPack(db);
    reader = DatabaseSentencePracticeCandidateReader(
      db,
      clock: FixedLearningClock(_now),
    );
    resolver = SentencePracticeContentResolver(reader);
  });

  tearDown(() async {
    if (!closed) {
      await db.close();
    }
  });

  test(
    'plan candidates prioritize due, active, then new and exclude mastered',
    () async {
      await _insertPlan(db);
      await _seedPlanWord(db, headword: 'new', definitions: const ['新词']);
      await _seedPlanWord(db, headword: 'active', definitions: const ['学习中']);
      await _seedPlanWord(
        db,
        headword: 'due',
        definitions: const ['', '  ', '待复习'],
      );
      await _seedPlanWord(db, headword: 'mastered', definitions: const ['已掌握']);
      await _seedPlanWord(
        db,
        headword: 'new',
        senseKey: 'new-second-sense',
        definitions: const ['重复词'],
      );
      await _insertCard(
        db,
        headword: 'due',
        state: 'review',
        due: _now.subtract(const Duration(hours: 1)),
      );
      await _insertCard(
        db,
        headword: 'active',
        state: 'review',
        due: _now.add(const Duration(days: 1)),
      );
      await _insertCard(
        db,
        headword: 'mastered',
        state: 'review',
        due: _now.subtract(const Duration(days: 1)),
      );
      await db
          .into(db.masteredWords)
          .insert(
            MasteredWordsCompanion.insert(
              canonicalWordKey: _key('mastered'),
              languageCode: 'en',
              masteredAt: _now,
            ),
          );

      final selection = await resolver.resolve(_config());

      expect(
        selection.contentSource,
        SentencePracticeContentSource.currentPlan,
      );
      expect(selection.sourcePlanId, _planId);
      expect(selection.targetWords.map((word) => word.headword), [
        'due',
        'active',
        'new',
      ]);
      expect(selection.targetWords.first.gloss, '待复习');
    },
  );

  test(
    'language override reads that language library and excludes mastered',
    () async {
      await _seedLibraryWord(
        db,
        languageCode: 'en',
        headword: 'ignored',
        definitions: const ['忽略'],
      );
      await _seedLibraryWord(
        db,
        languageCode: 'fr',
        headword: 'voyager',
        definitions: const ['', '旅行'],
      );
      await _seedLibraryWord(
        db,
        languageCode: 'fr',
        headword: 'mastered',
        definitions: const ['已掌握'],
      );
      await _seedLibraryWord(
        db,
        languageCode: 'fr',
        headword: 'VOYAGER',
        senseKey: 'second-sense',
        definitions: const ['重复'],
      );
      await db
          .into(db.masteredWords)
          .insert(
            MasteredWordsCompanion.insert(
              canonicalWordKey: _key('mastered', languageCode: 'fr'),
              languageCode: 'fr',
              masteredAt: _now,
            ),
          );

      final selection = await resolver.resolve(_config(languageCode: 'fr'));

      expect(
        selection.contentSource,
        SentencePracticeContentSource.languageLibrary,
      );
      expect(selection.sourcePlanId, null);
      expect(selection.targetWords.single.headword.toLowerCase(), 'voyager');
      expect(selection.targetWords.single.gloss, '旅行');
    },
  );

  test('language candidates are capped at 24 after headword dedupe', () async {
    for (var index = 0; index < 30; index++) {
      await _seedLibraryWord(
        db,
        languageCode: 'fr',
        headword: 'mot-$index',
        definitions: ['释义-$index'],
      );
    }
    await _seedLibraryWord(
      db,
      languageCode: 'fr',
      headword: 'MOT-0',
      senseKey: 'duplicate-sense',
      definitions: const ['重复'],
    );

    final words = await reader.readLanguageWords('fr');

    expect(words, hasLength(24));
    expect(
      words.map((word) => word.headword.toLowerCase()).toSet(),
      hasLength(24),
    );
  });

  test('large plan avoids the SQLite bind-variable limit', () async {
    await db.close();
    db = AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(_VariableLimitInterceptor(999)),
    );
    closed = false;
    reader = DatabaseSentencePracticeCandidateReader(
      db,
      clock: FixedLearningClock(_now),
    );
    resolver = SentencePracticeContentResolver(reader);
    await _insertPack(db);
    await _insertPlan(db);
    await _seedManyPlanWords(db, count: 1100);

    final selection = await resolver.resolve(_config());

    expect(selection.contentSource, SentencePracticeContentSource.currentPlan);
    expect(selection.targetWords, hasLength(24));
  });
  test('database read failure returns AI fallback', () async {
    await db.close();
    closed = true;

    final selection = await resolver.resolve(_config());

    expect(selection.contentSource, SentencePracticeContentSource.aiFallback);
    expect(selection.targetWords, isEmpty);
  });
}

Future<void> _insertPack(AppDatabase db) {
  return db
      .into(db.learningPacks)
      .insert(
        LearningPacksCompanion.insert(
          id: _packId,
          version: 1,
          title: 'English',
          languageCode: 'en',
          languageName: 'English',
          contentHash: 'hash.en',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<void> _insertPlan(AppDatabase db) async {
  await db
      .into(db.learningPlans)
      .insert(
        LearningPlansCompanion.insert(
          id: _planId,
          languageCode: 'en',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
  await db
      .into(db.learningPlanMaterials)
      .insert(
        LearningPlanMaterialsCompanion.insert(planId: _planId, packId: _packId),
      );
}

Future<void> _seedManyPlanWords(AppDatabase db, {required int count}) async {
  await db.batch((batch) {
    for (var index = 0; index < count; index++) {
      final headword = 'word-$index';
      final key = _key(headword);
      final definitions = ['释义-$index'];
      final sourceId = '$key.source';
      batch.insert(
        db.canonicalWords,
        CanonicalWordsCompanion.insert(
          key: key,
          languageCode: 'en',
          headword: headword,
          senseKey: 'base',
          definitionsJson: jsonEncode(definitions),
        ),
      );
      batch.insert(
        db.sourceWords,
        SourceWordsCompanion.insert(
          packId: _packId,
          id: sourceId,
          sortIndex: index,
          headword: headword,
          senseKey: 'base',
          definitionsJson: jsonEncode(definitions),
        ),
      );
      batch.insert(
        db.canonicalWordSources,
        CanonicalWordSourcesCompanion.insert(
          canonicalWordKey: key,
          packId: _packId,
          sourceWordId: sourceId,
        ),
      );
    }
  });
}

Future<void> _seedPlanWord(
  AppDatabase db, {
  required String headword,
  required List<String> definitions,
  String senseKey = 'base',
}) async {
  final key = _key(headword, senseKey: senseKey);
  await _insertCanonicalWord(
    db,
    key: key,
    languageCode: 'en',
    headword: headword,
    senseKey: senseKey,
    definitions: definitions,
  );
  const sourceId = 'source';
  await db
      .into(db.sourceWords)
      .insert(
        SourceWordsCompanion.insert(
          packId: _packId,
          id: '$key.$sourceId',
          sortIndex: 0,
          headword: headword,
          senseKey: senseKey,
          definitionsJson: jsonEncode(definitions),
        ),
      );
  await db
      .into(db.canonicalWordSources)
      .insert(
        CanonicalWordSourcesCompanion.insert(
          canonicalWordKey: key,
          packId: _packId,
          sourceWordId: '$key.$sourceId',
        ),
      );
}

Future<void> _seedLibraryWord(
  AppDatabase db, {
  required String languageCode,
  required String headword,
  required List<String> definitions,
  String senseKey = 'base',
}) {
  return _insertCanonicalWord(
    db,
    key: _key(headword, languageCode: languageCode, senseKey: senseKey),
    languageCode: languageCode,
    headword: headword,
    senseKey: senseKey,
    definitions: definitions,
  );
}

Future<void> _insertCanonicalWord(
  AppDatabase db, {
  required String key,
  required String languageCode,
  required String headword,
  required String senseKey,
  required List<String> definitions,
}) {
  return db
      .into(db.canonicalWords)
      .insert(
        CanonicalWordsCompanion.insert(
          key: key,
          languageCode: languageCode,
          headword: headword,
          senseKey: senseKey,
          definitionsJson: jsonEncode(definitions),
        ),
      );
}

Future<void> _insertCard(
  AppDatabase db, {
  required String headword,
  required String state,
  required DateTime due,
}) {
  final key = _key(headword);
  return db
      .into(db.learningCards)
      .insert(
        LearningCardsCompanion.insert(
          cardKey: '$_planId:$key',
          planId: _planId,
          canonicalWordKey: key,
          stability: 1,
          difficulty: 1,
          dueDate: due,
          lastReview: Value(_now.subtract(const Duration(days: 1))),
          reps: const Value(1),
          state: Value(state),
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

String _key(
  String headword, {
  String languageCode = 'en',
  String senseKey = 'base',
}) {
  return canonicalWordKey(
    languageCode: languageCode,
    headword: headword,
    senseKey: senseKey,
  );
}

SentencePracticeConfig _config({String languageCode = 'en'}) {
  return SentencePracticeConfig(
    languageCode: languageCode,
    languageName: languageCode == 'fr' ? '法语' : '英语',
    exerciseMode: SentencePracticeExerciseMode.sentence,
    topic: '',
    difficulty: SentencePracticeDifficulty.a1,
    questionCount: 5,
  );
}

class _VariableLimitInterceptor extends QueryInterceptor {
  _VariableLimitInterceptor(this.maxVariables);

  final int maxVariables;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (args.length > maxVariables) {
      throw StateError(
        'Query bound ${args.length} variables, above $maxVariables.',
      );
    }
    return executor.runSelect(statement, args);
  }
}
