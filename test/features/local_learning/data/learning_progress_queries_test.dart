import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_progress_queries.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/word_history.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);
const String _packId = 'pack.progress.en';

LearningQuestion _question(
  String id, {
  required String headword,
  LearningQuestionType type = LearningQuestionType.fillBlank,
  String? formKey,
  String? stem,
}) {
  return LearningQuestion(
    id: id,
    type: type,
    formKey: formKey,
    stem:
        stem ??
        (type == LearningQuestionType.fillBlank
            ? 'Practice ___.'
            : 'Practice $headword.'),
    options: type == LearningQuestionType.choice
        ? [headword, 'other']
        : const [],
    answers: [headword],
  );
}

LearningWord _word() {
  return LearningWord(
    id: 'word.study',
    headword: 'study',
    senseKey: 'learning',
    definitions: const ['学习'],
    forms: const [LearningForm(key: 'base', text: 'study')],
    questions: [
      _question(
        'word.study.general',
        headword: '学习',
        type: LearningQuestionType.choice,
      ),
      _question('word.study.base', headword: 'study', formKey: 'base'),
      _question(
        'word.study.base.two',
        headword: 'study',
        type: LearningQuestionType.dictation,
        formKey: 'base',
      ),
    ],
  );
}

LearningPack _pack() {
  return LearningPack(
    id: _packId,
    version: 1,
    title: 'Progress',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [_word()],
  );
}

LearningPack _scopePack(
  String id, {
  required String definition,
  required String example,
  required String questionPrefix,
}) {
  return LearningPack(
    id: id,
    version: 1,
    title: 'Source $id',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [
      LearningWord(
        id: '$id.word',
        headword: 'bank',
        senseKey: 'financial-institution',
        partOfSpeech: 'noun',
        definitions: [definition],
        examples: [LearningExample(text: example)],
        forms: const [LearningForm(key: 'base', text: 'bank')],
        questions: [
          _question(
            '$id.general',
            headword: 'bank',
            type: LearningQuestionType.choice,
            stem: '$questionPrefix general',
          ),
          _question(
            '$id.base',
            headword: 'bank',
            formKey: 'base',
            stem: '$questionPrefix base ___',
          ),
          _question(
            '$id.base.two',
            headword: 'bank',
            type: LearningQuestionType.dictation,
            formKey: 'base',
            stem: '$questionPrefix dictate ___',
          ),
        ],
      ),
    ],
  );
}

LearningPack _progressPack(String id, String headword) {
  return LearningPack(
    id: id,
    version: 1,
    title: id,
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [
      LearningWord(
        id: '$id.$headword',
        headword: headword,
        senseKey: headword,
        definitions: [headword],
        forms: [LearningForm(key: 'base', text: headword)],
        questions: [
          _question(
            '$id.general',
            headword: headword,
            type: LearningQuestionType.choice,
          ),
          _question('$id.base', headword: headword, formKey: 'base'),
          _question(
            '$id.base.two',
            headword: headword,
            type: LearningQuestionType.dictation,
            formKey: 'base',
          ),
        ],
      ),
    ],
  );
}

Future<void> _applyNew(
  LearningLibraryRepository library,
  LearningPack pack,
) async {
  final preview = await library.previewContentImport(
    LearningContentFile(packs: [pack]),
  );
  await library.applyContentImport(ContentImportPlan.fromPreview(preview));
}

Future<T> _nextWhere<T>(
  StreamIterator<T> iterator,
  bool Function(T value) matches,
) async {
  while (await iterator.moveNext()) {
    final value = iterator.current;
    if (matches(value)) {
      return value;
    }
  }
  throw StateError('The stream closed before a matching value was emitted.');
}

Future<AnswerWriteResult> _answerCorrectly({
  required StudyRepository study,
  required LearningPlan plan,
  required CanonicalWord word,
  required LearningQuestion question,
  required DateTime answeredAt,
}) {
  if (question.type == LearningQuestionType.choice) {
    return study.submitAnswer(
      plan: plan,
      canonicalWordKey: word.key,
      canonicalQuestionKey: question.id,
      localDate: '2026-10-22',
      optionIndex: question.options.indexOf(question.answers.first),
      answeredAt: answeredAt,
    );
  }
  return study.submitAnswer(
    plan: plan,
    canonicalWordKey: word.key,
    canonicalQuestionKey: question.id,
    localDate: '2026-10-22',
    answerText: question.answers.first,
    answeredAt: answeredAt,
  );
}

Future<void> _completeNewItem({
  required StudyRepository study,
  required LearningPlan plan,
  required CanonicalWord word,
  required String localDate,
}) async {
  await study.beginLearningWord(
    planId: plan.id,
    localDate: localDate,
    canonicalWordKey: word.key,
    changedAt: _now,
  );
  final dictation = word.questions.firstWhere(
    (question) => question.type == LearningQuestionType.dictation,
  );
  await study.submitLearningAnswer(
    plan: plan,
    canonicalWordKey: word.key,
    canonicalQuestionKey: dictation.id,
    presentedQuestion: dictation,
    localDate: localDate,
    answerText: dictation.answers.first,
    answeredAt: _now,
  );
  final ordinary = word.questions.firstWhere(
    (question) => question.type != LearningQuestionType.dictation,
  );
  for (var index = 0; index < 3; index++) {
    final question = ordinary;
    if (question.type == LearningQuestionType.choice) {
      await study.submitLearningAnswer(
        plan: plan,
        canonicalWordKey: word.key,
        canonicalQuestionKey: question.id,
        presentedQuestion: question,
        localDate: localDate,
        optionIndex: question.options.indexOf(question.answers.first),
        answeredAt: _now.add(Duration(minutes: index + 1)),
      );
    } else {
      await study.submitLearningAnswer(
        plan: plan,
        canonicalWordKey: word.key,
        canonicalQuestionKey: question.id,
        presentedQuestion: question,
        localDate: localDate,
        answerText: question.answers.first,
        answeredAt: _now.add(Duration(minutes: index + 1)),
      );
    }
  }
}

final class _CountingLibrary extends LearningLibraryRepository {
  _CountingLibrary(super.database, {super.clock});

  int matchingWordsIncludingMasteredCalls = 0;

  @override
  Future<List<CanonicalWord>> matchingWordsIncludingMastered(
    LearningPlan plan,
  ) {
    matchingWordsIncludingMasteredCalls++;
    return super.matchingWordsIncludingMastered(plan);
  }
}

void main() {
  late AppDatabase database;
  late FixedLearningClock clock;
  late LearningLibraryRepository library;
  late StudyRepository study;
  late LearningStatsRepository stats;
  late MasteredWordStore mastered;
  late LearningProgressQueries queries;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    clock = FixedLearningClock(_now);
    library = LearningLibraryRepository(database, clock: clock);
    study = StudyRepository(database, clock: clock, library: library);
    stats = LearningStatsRepository(database, clock: clock, library: library);
    mastered = MasteredWordStore(database);
    queries = LearningProgressQueries(
      database: database,
      library: library,
      study: study,
      stats: stats,
      mastered: mastered,
      clock: clock,
    );
  });

  Future<LearningPlan> importPlan() async {
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [_pack()]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
    return library.savePlan(
      languageCode: 'en',
      materialIds: const [_packId],
      dailyNewCount: 1,
    );
  }

  Future<({LearningPlan plan, CanonicalWord word, StudyDay day})>
  prepare() async {
    final plan = await importPlan();
    final word = (await library.matchingWords(plan)).single;
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    return (plan: plan, word: word, day: day);
  }

  test('stats emits after card and mastered changes', () async {
    final plan = await importPlan();
    final iterator = StreamIterator(queries.watchStats(plan));
    addTearDown(iterator.cancel);

    final initial = await _nextWhere(iterator, (_) => true);
    expect(initial!.overview.learnedCount, 0);
    expect(initial.overview.masteredCount, 0);
    expect(initial.words.single.card, isNull);
    expect(initial.words.single.mastered, isFalse);

    final word = initial.words.single.word;
    await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.good,
      reviewedAt: _now,
    );

    final learned = await _nextWhere(
      iterator,
      (value) => value?.overview.learnedCount == 1,
    );
    expect(learned!.overview.masteredCount, 0);
    expect(learned.words.single.card?.lastReview, isNotNull);
    expect(learned.words.single.mastered, isFalse);

    await mastered.markMastered(
      canonicalWordKey: word.key,
      languageCode: word.languageCode,
      masteredAt: _now,
    );

    final marked = await _nextWhere(
      iterator,
      (value) => value?.overview.masteredCount == 1,
    );
    expect(marked!.words.single.mastered, isTrue);
  });

  test('word detail emits after an attempt and mastered toggle', () async {
    final seeded = await prepare();
    final iterator = StreamIterator(
      queries.watchWordDetail(planId: seeded.plan.id, wordId: seeded.word.key),
    );
    addTearDown(iterator.cancel);

    final initial = await _nextWhere(iterator, (_) => true);
    expect(initial!.history, isEmpty);
    expect(initial.mastered, isFalse);

    await _answerCorrectly(
      study: study,
      plan: seeded.plan,
      word: seeded.word,
      question: seeded.word.questions.first,
      answeredAt: _now,
    );

    final answered = await _nextWhere(
      iterator,
      (value) => value?.history.length == 1,
    );
    expect(answered!.history.single, isA<AttemptHistoryEntry>());

    await mastered.markMastered(
      canonicalWordKey: seeded.word.key,
      languageCode: seeded.word.languageCode,
      masteredAt: _now,
    );

    final marked = await _nextWhere(
      iterator,
      (value) => value?.mastered == true,
    );
    expect(marked!.history, hasLength(1));
  });

  test('word detail uses only the current plan source content', () async {
    await _applyNew(
      library,
      _scopePack(
        'pack.a',
        definition: 'n.银行',
        example: 'A example',
        questionPrefix: 'A',
      ),
    );
    await _applyNew(
      library,
      _scopePack(
        'pack.b',
        definition: 'n.银行（金融机构）',
        example: 'B example',
        questionPrefix: 'B',
      ),
    );
    final plan = await library.savePlan(
      languageCode: 'en',
      materialIds: const ['pack.a'],
      dailyNewCount: 1,
    );
    final word = (await library.matchingWords(plan)).single;
    final iterator = StreamIterator(
      queries.watchWordDetail(planId: plan.id, wordId: word.key),
    );
    addTearDown(iterator.cancel);

    final detail = await _nextWhere(iterator, (_) => true);

    expect(detail!.word.definitions, ['n.银行']);
    expect(detail.word.examples.map((example) => example.text), ['A example']);
    expect(detail.word.questions.map((question) => question.stem), [
      'A general',
      'A base ___',
      'A dictate ___',
    ]);
  });

  test('word detail does not fall back to unselected global content', () async {
    await _applyNew(
      library,
      _scopePack(
        'pack.a',
        definition: 'n.银行',
        example: 'A example',
        questionPrefix: 'A',
      ),
    );
    await _applyNew(
      library,
      _scopePack(
        'pack.b',
        definition: 'n.银行（金融机构）',
        example: 'B example',
        questionPrefix: 'B',
      ),
    );
    final plan = await library.savePlan(
      languageCode: 'en',
      materialIds: const ['pack.a'],
      dailyNewCount: 1,
    );
    final word = (await library.matchingWords(plan)).single;
    final iterator = StreamIterator(
      queries.watchWordDetail(planId: plan.id, wordId: word.key),
    );
    addTearDown(iterator.cancel);

    expect(await _nextWhere(iterator, (value) => value != null), isNotNull);

    await library.deleteSource('pack.a');

    expect(await _nextWhere(iterator, (value) => value == null), isNull);
  });

  test(
    'missing word detail returns null after the plan no longer contains it',
    () async {
      final plan = await importPlan();
      final word = (await library.matchingWords(plan)).single;
      final iterator = StreamIterator(
        queries.watchWordDetail(planId: plan.id, wordId: word.key),
      );
      addTearDown(iterator.cancel);

      expect(await _nextWhere(iterator, (_) => true), isNotNull);

      await (database.delete(
        database.learningPacks,
      )..where((row) => row.id.equals(_packId))).go();

      expect(await _nextWhere(iterator, (value) => value == null), isNull);
    },
  );

  test('settlement reads an unprepared day without creating one', () async {
    final plan = await importPlan();
    final iterator = StreamIterator(
      queries.watchSettlement(plan: plan, localDate: '2026-10-22'),
    );
    addTearDown(iterator.cancel);

    expect(await _nextWhere(iterator, (value) => value == null), isNull);
    expect(await database.select(database.dailyItems).get(), isEmpty);
  });

  test(
    'settlement ignores review cards outside the selected materials',
    () async {
      await _applyNew(library, _progressPack('pack.a', 'bank'));
      await _applyNew(library, _progressPack('pack.b', 'travel'));
      final plan = await library.savePlan(
        languageCode: 'en',
        materialIds: const ['pack.a'],
        dailyNewCount: 1,
      );
      final bank = (await library.matchingWords(plan)).single;
      final travel = (await library.findCanonicalWordsByKeys([
        canonicalWordKey(
          languageCode: 'en',
          headword: 'travel',
          senseKey: 'travel',
        ),
      ])).single;
      await database.batch((batch) {
        batch.insertAll(database.learningCards, [
          LearningCardRow(
            cardId: 1,
            cardKey: cardKeyFor(plan.id, bank.key),
            planId: plan.id,
            canonicalWordKey: bank.key,
            stability: 2.5,
            difficulty: 5,
            dueDate: _now.add(const Duration(days: 2)),
            lastReview: _now.subtract(const Duration(days: 1)),
            elapsedDays: 1,
            scheduledDays: 2,
            reps: 1,
            lapses: 0,
            state: LearningCardState.review.wire,
            createdAt: _now.subtract(const Duration(days: 2)),
            updatedAt: _now.subtract(const Duration(days: 1)),
          ),
          LearningCardRow(
            cardId: 2,
            cardKey: cardKeyFor(plan.id, travel.key),
            planId: plan.id,
            canonicalWordKey: travel.key,
            stability: 2.5,
            difficulty: 5,
            dueDate: _now.add(const Duration(days: 1)),
            lastReview: _now.subtract(const Duration(days: 2)),
            elapsedDays: 1,
            scheduledDays: 1,
            reps: 1,
            lapses: 0,
            state: LearningCardState.review.wire,
            createdAt: _now.subtract(const Duration(days: 3)),
            updatedAt: _now.subtract(const Duration(days: 2)),
          ),
        ]);
      });
      await study.loadOrCreateDay(plan: plan, clock: clock);
      final iterator = StreamIterator(
        queries.watchSettlement(plan: plan, localDate: '2026-10-22'),
      );
      addTearDown(iterator.cancel);

      final settlement = await _nextWhere(iterator, (value) => value != null);

      expect(settlement!.nextReviewAt, _now.add(const Duration(days: 2)));
    },
  );

  test('settlement emits after the final daily item completes', () async {
    final seeded = await prepare();
    final iterator = StreamIterator(
      queries.watchSettlement(
        plan: seeded.plan,
        localDate: seeded.day.localDate,
      ),
    );
    addTearDown(iterator.cancel);

    final initial = await _nextWhere(iterator, (_) => true);
    expect(initial!.completedCount, 0);
    expect(initial.totalCount, 1);
    expect(initial.newCount, 1);
    expect(initial.reviewCount, 0);
    expect(initial.nextReviewAt, isNull);

    await _completeNewItem(
      study: study,
      plan: seeded.plan,
      word: seeded.word,
      localDate: seeded.day.localDate,
    );

    final completed = await _nextWhere(
      iterator,
      (value) =>
          value != null &&
          value.completedCount == value.totalCount &&
          value.nextReviewAt != null,
    );
    expect(completed!.completedCount, 1);
    expect(completed.totalCount, 1);
    expect(completed.nextReviewAt, isNotNull);
  });

  test(
    'progress streams load full scope only when stats is subscribed',
    () async {
      final seeded = await prepare();
      final counting = _CountingLibrary(database, clock: clock);
      final countingStudy = StudyRepository(
        database,
        clock: clock,
        library: counting,
      );
      final countingQueries = LearningProgressQueries(
        database: database,
        library: counting,
        study: countingStudy,
        stats: LearningStatsRepository(
          database,
          clock: clock,
          library: counting,
        ),
        mastered: mastered,
        clock: clock,
      );

      final detailIterator = StreamIterator(
        countingQueries.watchWordDetail(
          planId: seeded.plan.id,
          wordId: seeded.word.key,
        ),
      );
      addTearDown(detailIterator.cancel);
      final settlementIterator = StreamIterator(
        countingQueries.watchSettlement(
          plan: seeded.plan,
          localDate: seeded.day.localDate,
        ),
      );
      addTearDown(settlementIterator.cancel);

      expect(await _nextWhere(detailIterator, (_) => true), isNotNull);
      expect(await _nextWhere(settlementIterator, (_) => true), isNotNull);
      expect(counting.matchingWordsIncludingMasteredCalls, 0);

      final statsIterator = StreamIterator(
        countingQueries.watchStats(seeded.plan),
      );
      addTearDown(statsIterator.cancel);
      expect(await _nextWhere(statsIterator, (_) => true), isNotNull);
      expect(counting.matchingWordsIncludingMasteredCalls, 1);
    },
  );
}
