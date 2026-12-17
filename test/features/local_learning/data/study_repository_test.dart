import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

final DateTime _t0 = DateTime.utc(2026, 10, 22, 8);

LearningQuestion _question(
  String id, {
  required String stem,
  List<String> answers = const ['meeting'],
  LearningQuestionType type = LearningQuestionType.choice,
  List<String> options = const [],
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
  List<LearningForm>? forms,
  List<String> definitions = const ['释义'],
  List<LearningQuestion>? questions,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: senseKey ?? headword,
    forms: forms ?? [LearningForm(key: 'base', text: headword)],
    definitions: definitions,
    questions: questions ?? _defaultQuestions(id, headword),
  );
}

List<LearningQuestion> _scopedReviewQuestions(String prefix, String headword) {
  return [
    _question(
      '$prefix.general',
      stem: '$prefix general',
      answers: ['$prefix meaning'],
    ),
    _question(
      '$prefix.base',
      stem: '$prefix base ___',
      type: LearningQuestionType.fillBlank,
      formKey: 'base',
      answers: [headword],
    ),
    _question(
      '$prefix.base.two',
      stem: '$prefix dictate ___',
      type: LearningQuestionType.dictation,
      formKey: 'base',
      answers: [headword],
    ),
  ];
}

/// One general question plus two distinct base-form questions, the smallest
/// set the v3 content codec accepts for a word with one form.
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

/// The same question set under two source-word ids, so both packs merge into
/// one canonical word with one shared question stream.
List<LearningQuestion> _sharedMeetingQuestions(String wordId) {
  return [
    _question(
      '$wordId.general',
      stem: 'Translate meeting.',
      answers: const ['meeting'],
    ),
    _question(
      '$wordId.base',
      stem: 'Write the base form: ___',
      type: LearningQuestionType.fillBlank,
      formKey: 'base',
      answers: const ['meeting'],
    ),
    _question(
      '$wordId.base.two',
      stem: 'Spell the base form: ___',
      type: LearningQuestionType.dictation,
      formKey: 'base',
      answers: const ['meeting'],
    ),
  ];
}

LearningPack _pack(String id, List<LearningWord> words) {
  return LearningPack(
    id: id,
    version: 1,
    title: id,
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: words,
  );
}

String _key(String headword, {String languageCode = 'en', String? senseKey}) {
  return canonicalWordKey(
    languageCode: languageCode,
    headword: headword,
    senseKey: senseKey ?? headword,
  );
}

void main() {
  late AppDatabase db;
  late FixedLearningClock clock;
  late LearningLibraryRepository library;
  late StudyRepository study;
  late LearningStatsRepository stats;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    clock = FixedLearningClock(_t0);
    library = LearningLibraryRepository(db, clock: clock);
    study = StudyRepository(db, clock: clock, library: library);
    stats = LearningStatsRepository(db, clock: clock, library: library);
  });

  Future<void> importPack(LearningPack pack) async {
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [pack]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
  }

  Future<LearningPlan> savePlan({
    List<String>? materialIds,
    int dailyNewCount = 10,
  }) async {
    final ids =
        materialIds ??
        (await library.listResourceMaterials()).map((m) => m.id).toList();
    return library.savePlan(
      languageCode: 'en',
      materialIds: ids,
      dailyNewCount: dailyNewCount,
    );
  }

  Future<void> addDueReviewCard(String planId, String canonicalWordKey) async {
    await db
        .into(db.learningCards)
        .insert(
          LearningCardRow(
            cardId: stableCardId(planId, canonicalWordKey),
            cardKey: cardKeyFor(planId, canonicalWordKey),
            planId: planId,
            canonicalWordKey: canonicalWordKey,
            stability: 2.5,
            difficulty: 5,
            dueDate: _t0.subtract(const Duration(hours: 1)),
            lastReview: _t0.subtract(const Duration(days: 1)),
            elapsedDays: 1,
            scheduledDays: 1,
            reps: 1,
            lapses: 0,
            state: LearningCardState.review.wire,
            createdAt: _t0.subtract(const Duration(days: 2)),
            updatedAt: _t0.subtract(const Duration(days: 1)),
          ),
        );
  }

  Future<CanonicalWord> matchingWord(String headword) async {
    final plan = (await library.currentPlan())!;
    return (await library.matchingWords(plan))
        .firstWhere((word) => word.headword == headword);
  }

  Future<AnswerWriteResult> answerQuestion(
    LearningPlan plan,
    CanonicalWord word,
    LearningQuestion question, {
    required String localDate,
    required DateTime answeredAt,
  }) {
    if (question.type == LearningQuestionType.choice) {
      return study.submitAnswer(
        plan: plan,
        canonicalWordKey: word.key,
        canonicalQuestionKey: question.id,
        localDate: localDate,
        optionIndex: question.options.indexOf(question.answers.first),
        answeredAt: answeredAt,
      );
    }
    return study.submitAnswer(
      plan: plan,
      canonicalWordKey: word.key,
      canonicalQuestionKey: question.id,
      localDate: localDate,
      answerText: question.answers.first,
      answeredAt: answeredAt,
    );
  }

  Future<void> completeWord(
    LearningPlan plan,
    CanonicalWord word, {
    required String localDate,
    required DateTime startedAt,
  }) async {
    await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.good,
      reviewedAt: startedAt,
      localDate: localDate,
    );
    for (var index = 0; index < word.questions.length; index++) {
      await answerQuestion(
        plan,
        word,
        word.questions[index],
        localDate: localDate,
        answeredAt: startedAt.add(Duration(minutes: index + 1)),
      );
    }
  }

  Future<({LearningPlan plan, DailyItem item, CanonicalWord word})>
  seedNewWord({
    String source = 'source.learning-state',
    String id = 'meeting',
  }) async {
    await importPack(_pack(source, [_word(id: id, headword: id)]));
    final plan = await savePlan(dailyNewCount: 1);
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    final view = day.items.single;
    return (plan: plan, item: view.item, word: view.word);
  }

  Future<AnswerWriteResult> answerLearning(
    LearningPlan plan,
    CanonicalWord word, {
    required String localDate,
    required DateTime answeredAt,
    bool correct = true,
  }) {
    final questions = filterStudyQuestions(word).questions;
    final question = questions.firstWhere(
      (question) => question.type != LearningQuestionType.choice,
    );
    return study.submitLearningAnswer(
      plan: plan,
      canonicalWordKey: word.key,
      canonicalQuestionKey: question.id,
      localDate: localDate,
      answerText: correct ? question.answers.first : 'definitely wrong',
      answeredAt: answeredAt,
    );
  }

  test('today uses only the current plan scope and canonical keys', () async {
    await importPack(
      _pack('source.scope', [
        _word(id: 'meeting', headword: 'meeting'),
        _word(id: 'travel', headword: 'travel'),
      ]),
    );
    await importPack(
      _pack('source.outside', [_word(id: 'apple', headword: 'apple')]),
    );
    final plan = await savePlan(materialIds: ['source.scope']);

    final day = await study.loadOrCreateDay(plan: plan, clock: clock);

    expect(day.newItems, hasLength(2));
    expect(day.items.map((item) => item.word.headword).toSet(), {
      'meeting',
      'travel',
    });
    expect(day.items.map((item) => item.wordKey).toSet(), {
      _key('meeting'),
      _key('travel'),
    });
    expect(day.reviewItems, isEmpty);
  });

  test("plan edit increases today's new-word quota immediately", () async {
    await importPack(
      _pack('source.quota-up', [
        _word(id: 'alpha', headword: 'alpha'),
        _word(id: 'beta', headword: 'beta'),
        _word(id: 'gamma', headword: 'gamma'),
        _word(id: 'delta', headword: 'delta'),
      ]),
    );
    final initial = await savePlan(dailyNewCount: 2);
    final first = await study.loadOrCreateDay(plan: initial, clock: clock);
    expect(first.newItems, hasLength(2));

    final edited = await savePlan(dailyNewCount: 4);
    final refreshed = await study.loadOrCreateDay(plan: edited, clock: clock);

    expect(refreshed.newItems, hasLength(4));
    expect(
      refreshed.items.map((item) => item.wordKey),
      containsAll(first.items.map((item) => item.wordKey)),
    );

    final repeated = await study.loadOrCreateDay(plan: edited, clock: clock);
    expect(
      repeated.items.map((item) => item.wordKey),
      orderedEquals(refreshed.items.map((item) => item.wordKey)),
    );
  });

  test('plan edit decreases quota without deleting started items', () async {
    await importPack(
      _pack('source.quota-down', [
        _word(id: 'alpha', headword: 'alpha'),
        _word(id: 'beta', headword: 'beta'),
        _word(id: 'gamma', headword: 'gamma'),
        _word(id: 'delta', headword: 'delta'),
      ]),
    );
    final initial = await savePlan(dailyNewCount: 4);
    final first = await study.loadOrCreateDay(plan: initial, clock: clock);
    final startedKey = first.newItems.first.wordKey;
    await study.beginLearningWord(
      planId: initial.id,
      localDate: first.localDate,
      canonicalWordKey: startedKey,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );

    final edited = await savePlan(dailyNewCount: 2);
    final refreshed = await study.loadOrCreateDay(plan: edited, clock: clock);

    expect(refreshed.newItems, hasLength(2));
    expect(refreshed.items.any((item) => item.wordKey == startedKey), isTrue);
    final stored = await (db.select(
      db.dailyItems,
    )..where((row) => row.planId.equals(edited.id))).get();
    expect(
      stored.where((row) => row.itemType == DailyItemType.newItem.wire),
      hasLength(2),
    );
  });

  test(
    'material switch preserves history and grants the new scope a full quota',
    () async {
      await importPack(
        _pack('source.scope-business', [
          _word(id: 'meeting', headword: 'meeting'),
          _word(id: 'email', headword: 'email'),
          _word(id: 'budget', headword: 'budget'),
        ]),
      );
      await importPack(
        _pack('source.scope-travel', [
          _word(id: 'travel', headword: 'travel'),
          _word(id: 'lunch', headword: 'lunch'),
          _word(id: 'ticket', headword: 'ticket'),
        ]),
      );
      final initial = await savePlan(
        materialIds: ['source.scope-business'],
        dailyNewCount: 3,
      );
      final first = await study.loadOrCreateDay(plan: initial, clock: clock);
      final completedBusinessKey = _key('meeting');
      final unstartedBusinessKey = _key('email');
      await completeWord(
        initial,
        await matchingWord('meeting'),
        localDate: first.localDate,
        startedAt: _t0.add(const Duration(minutes: 2)),
      );

      final ticketKey = _key('ticket');
      await db
          .into(db.learningCards)
          .insert(
            LearningCardRow(
              cardId: stableCardId(initial.id, ticketKey),
              cardKey: cardKeyFor(initial.id, ticketKey),
              planId: initial.id,
              canonicalWordKey: ticketKey,
              stability: 2.5,
              difficulty: 5,
              dueDate: _t0.subtract(const Duration(hours: 1)),
              lastReview: _t0.subtract(const Duration(days: 1)),
              elapsedDays: 1,
              scheduledDays: 1,
              reps: 1,
              lapses: 0,
              state: LearningCardState.review.wire,
              createdAt: _t0.subtract(const Duration(days: 2)),
              updatedAt: _t0.subtract(const Duration(days: 1)),
            ),
          );

      final edited = await savePlan(
        materialIds: ['source.scope-travel'],
        dailyNewCount: 2,
      );
      final refreshed = await study.loadOrCreateDay(plan: edited, clock: clock);

      expect(refreshed.newItems, hasLength(3));
      final pendingTravelItems = refreshed.newItems
          .where((item) => item.item.status == DailyItemStatus.pending)
          .toList(growable: false);
      expect(pendingTravelItems, hasLength(2));
      expect(
        pendingTravelItems.map((item) => item.word.sources.single.packId),
        everyElement('source.scope-travel'),
      );
      expect(
        refreshed.newItems.map((item) => item.wordKey),
        contains(completedBusinessKey),
      );
      expect(refreshed.reviewItems, hasLength(1));
      expect(refreshed.reviewItems.single.wordKey, ticketKey);

      final stored = await (db.select(
        db.dailyItems,
      )..where((row) => row.planId.equals(edited.id))).get();
      expect(
        stored.where(
          (row) =>
              row.canonicalWordKey == completedBusinessKey &&
              row.status == DailyItemStatus.done.wire,
        ),
        hasLength(1),
      );
      expect(
        stored.where((row) => row.canonicalWordKey == unstartedBusinessKey),
        isEmpty,
      );

      final switchedBack = await savePlan(
        materialIds: ['source.scope-business'],
        dailyNewCount: 2,
      );
      final businessAgain = await study.loadOrCreateDay(
        plan: switchedBack,
        clock: clock,
      );
      expect(businessAgain.newItems, hasLength(2));
      expect(
        businessAgain.newItems.map((item) => item.word.sources.single.packId),
        everyElement('source.scope-business'),
      );
    },
  );

  test(
    'plan edit removes unstarted reviews from the previous material',
    () async {
      await importPack(
        _pack('source.review-business', [
          _word(id: 'review', headword: 'review'),
          _word(id: 'meeting', headword: 'meeting'),
        ]),
      );
      await importPack(
        _pack('source.review-travel', [
          _word(id: 'travel', headword: 'travel'),
        ]),
      );
      final initial = await savePlan(
        materialIds: ['source.review-business'],
        dailyNewCount: 1,
      );
      final reviewKey = _key('review');
      await addDueReviewCard(initial.id, reviewKey);

      final first = await study.loadOrCreateDay(plan: initial, clock: clock);
      expect(first.newItems.single.wordKey, _key('meeting'));
      expect(first.reviewItems.single.wordKey, reviewKey);

      final edited = await savePlan(
        materialIds: ['source.review-travel'],
        dailyNewCount: 1,
      );
      final refreshed = await study.loadOrCreateDay(plan: edited, clock: clock);

      expect(refreshed.newItems.single.wordKey, _key('travel'));
      expect(refreshed.reviewItems, isEmpty);
      expect(await study.loadCard(edited.id, reviewKey), isNotNull);

      final stored = await (db.select(
        db.dailyItems,
      )..where((row) => row.planId.equals(edited.id))).get();
      expect(
        stored.where(
          (row) =>
              row.canonicalWordKey == reviewKey &&
              row.itemType == DailyItemType.review.wire,
        ),
        isEmpty,
      );
    },
  );

  test(
    'first load excludes due reviews outside the selected materials',
    () async {
      await importPack(
        _pack('source.review-independent-load', [
          _word(id: 'review', headword: 'review'),
        ]),
      );
      await importPack(
        _pack('source.travel-independent-load', [
          _word(id: 'travel', headword: 'travel'),
        ]),
      );
      final plan = await savePlan(
        materialIds: ['source.travel-independent-load'],
        dailyNewCount: 1,
      );
      final reviewKey = _key('review');
      await addDueReviewCard(plan.id, reviewKey);

      final day = await study.loadOrCreateDay(plan: plan, clock: clock);

      expect(day.newItems.single.wordKey, _key('travel'));
      expect(day.reviewItems, isEmpty);
      expect(await study.loadCard(plan.id, reviewKey), isNotNull);
    },
  );

  test('an already started out-of-scope review can finish', () async {
    await importPack(
      _pack('source.review-started', [_word(id: 'review', headword: 'review')]),
    );
    await importPack(
      _pack('source.review-travel', [_word(id: 'travel', headword: 'travel')]),
    );
    final initial = await savePlan(
      materialIds: ['source.review-started'],
      dailyNewCount: 1,
    );
    final reviewKey = _key('review');
    await addDueReviewCard(initial.id, reviewKey);
    final first = await study.loadOrCreateDay(plan: initial, clock: clock);
    final review = first.reviewItems.single;
    await study.saveReviewQuestion(
      planId: initial.id,
      localDate: first.localDate,
      canonicalWordKey: reviewKey,
      slot: ReviewQuestionSlot.other,
      canonicalQuestionKey: review.word.questions.first.id,
      selectedAt: _t0.add(const Duration(minutes: 1)),
    );

    final edited = await savePlan(
      materialIds: ['source.review-travel'],
      dailyNewCount: 1,
    );
    final refreshed = await study.loadOrCreateDay(plan: edited, clock: clock);

    expect(refreshed.reviewItems.single.wordKey, reviewKey);
    expect(
      refreshed.reviewItems.single.word.sources.single.packId,
      'source.review-started',
    );
  });

  test('a protected item keeps its original source projection', () async {
    await importPack(
      _pack('source.protected.b', [
        _word(
          id: 'protected.b',
          headword: 'shared',
          definitions: const ['n.B'],
          questions: _scopedReviewQuestions('B', 'shared'),
        ),
      ]),
    );
    await importPack(
      _pack('source.protected.a', [
        _word(
          id: 'protected.a',
          headword: 'shared',
          definitions: const ['n.A'],
          questions: _scopedReviewQuestions('A', 'shared'),
        ),
      ]),
    );
    await importPack(
      _pack('source.protected.c', [
        _word(
          id: 'protected.c',
          headword: 'shared',
          definitions: const ['n.C'],
          questions: _scopedReviewQuestions('C', 'shared'),
        ),
      ]),
    );
    final initial = await savePlan(
      materialIds: ['source.protected.b'],
      dailyNewCount: 1,
    );
    final sharedKey = _key('shared');
    await addDueReviewCard(initial.id, sharedKey);
    final first = await study.loadOrCreateDay(plan: initial, clock: clock);
    final review = first.reviewItems.single;
    await study.saveReviewQuestion(
      planId: initial.id,
      localDate: first.localDate,
      canonicalWordKey: sharedKey,
      slot: ReviewQuestionSlot.other,
      canonicalQuestionKey: review.word.questions
          .firstWhere(
            (question) => question.type == LearningQuestionType.fillBlank,
          )
          .id,
      selectedAt: _t0.add(const Duration(minutes: 1)),
    );

    final edited = await savePlan(
      materialIds: ['source.protected.a'],
      dailyNewCount: 1,
    );
    final refreshed = await study.loadOrCreateDay(plan: edited, clock: clock);
    final protected = refreshed.reviewItems.single;

    expect(protected.word.definitions, ['n.B']);
    expect(protected.word.sources.single.packId, 'source.protected.b');
    expect(
      protected.word.questions.map((question) => question.stem),
      everyElement(startsWith('B ')),
    );
  });

  test(
    'legacy generation markers are upgraded once and stay idempotent',
    () async {
      await importPack(
        _pack('source.legacy-marker', [
          _word(id: 'alpha', headword: 'alpha'),
          _word(id: 'beta', headword: 'beta'),
          _word(id: 'gamma', headword: 'gamma'),
        ]),
      );
      final initial = await savePlan(dailyNewCount: 2);
      final first = await study.loadOrCreateDay(plan: initial, clock: clock);
      final edited = await savePlan(dailyNewCount: 3);
      final markerKey =
          'local_learning.daily_queue_generated.'
          '${jsonEncode([initial.id, first.localDate])}';
      await (db.update(
        db.syncState,
      )..where((row) => row.key.equals(markerKey))).write(
        SyncStateCompanion(
          value: const Value('generated'),
          updatedAt: Value(_t0.add(const Duration(hours: 1))),
        ),
      );

      final firstRefresh = await study.loadOrCreateDay(
        plan: edited,
        clock: clock,
      );
      final markerAfter = await (db.select(
        db.syncState,
      )..where((row) => row.key.equals(markerKey))).getSingle();
      final secondRefresh = await study.loadOrCreateDay(
        plan: edited,
        clock: clock,
      );

      expect(firstRefresh.newItems, hasLength(3));
      expect(markerAfter.value, startsWith('v3:'));
      expect(
        secondRefresh.items.map((item) => item.wordKey),
        firstRefresh.items.map((item) => item.wordKey),
      );
    },
  );

  test(
    'saving identical plan semantics does not reorder the frozen day',
    () async {
      await importPack(
        _pack('source.same-signature', [
          _word(id: 'alpha', headword: 'alpha'),
          _word(id: 'beta', headword: 'beta'),
          _word(id: 'gamma', headword: 'gamma'),
        ]),
      );
      final materialIds = (await library.listResourceMaterials())
          .map((material) => material.id)
          .toList();
      final initial = await savePlan(
        materialIds: materialIds,
        dailyNewCount: 2,
      );
      final before = await study.loadOrCreateDay(plan: initial, clock: clock);
      final markerKey =
          'local_learning.daily_queue_generated.'
          '${jsonEncode([initial.id, before.localDate])}';
      final markerBefore = await (db.select(
        db.syncState,
      )..where((row) => row.key.equals(markerKey))).getSingle();

      final laterLibrary = LearningLibraryRepository(
        db,
        clock: FixedLearningClock(_t0.add(const Duration(hours: 1))),
      );
      final samePlan = await laterLibrary.savePlan(
        languageCode: 'en',
        materialIds: materialIds,
        dailyNewCount: 2,
      );
      final unchanged = await study.loadOrCreateDay(
        plan: samePlan,
        clock: clock,
      );
      final markerAfter = await (db.select(
        db.syncState,
      )..where((row) => row.key.equals(markerKey))).getSingle();

      expect(
        unchanged.items.map((item) => item.wordKey),
        orderedEquals(before.items.map((item) => item.wordKey)),
      );
      expect(markerAfter.value, markerBefore.value);
    },
  );
  test(
    'a newly imported material does not join the day until the plan selects it',
    () async {
      await importPack(
        _pack('source.day-one', [_word(id: 'meeting', headword: 'meeting')]),
      );
      final plan = await savePlan();
      final first = await study.loadOrCreateDay(plan: plan, clock: clock);

      await importPack(
        _pack('source.day-two', [_word(id: 'new-word', headword: 'new-word')]),
      );
      await study.reconcileTodayForPlan(
        plan,
        _t0.add(const Duration(hours: 1)),
      );
      final sameDay = await study.loadOrCreateDay(plan: plan, clock: clock);

      expect(
        sameDay.items.any((item) => item.wordKey == _key('new-word')),
        isFalse,
      );
      expect(
        sameDay.items.map((item) => item.wordKey),
        first.items.map((i) => i.wordKey),
      );

      final tomorrow = await study.loadOrCreateDay(
        plan: plan,
        clock: FixedLearningClock(_t0.add(const Duration(days: 1))),
      );
      expect(tomorrow.localDate, '2026-10-23');
      expect(
        tomorrow.items.any((item) => item.wordKey == _key('new-word')),
        isFalse,
      );

      // Only saving the plan with the new material admits the word.
      final expanded = await savePlan();
      final expandedDay = await study.loadOrCreateDay(
        plan: expanded,
        clock: FixedLearningClock(_t0.add(const Duration(days: 1, hours: 1))),
      );
      expect(
        expandedDay.items.any((item) => item.wordKey == _key('new-word')),
        isTrue,
      );
    },
  );

  test('stats count only words and events in the current plan scope', () async {
    await importPack(
      _pack('source.stats', [_word(id: 'meeting', headword: 'meeting')]),
    );
    await importPack(
      _pack('source.stats-other', [_word(id: 'travel', headword: 'travel')]),
    );
    final plan = await savePlan(materialIds: ['source.stats']);
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    await completeWord(
      plan,
      await matchingWord('meeting'),
      localDate: day.localDate,
      startedAt: _t0.add(const Duration(minutes: 5)),
    );

    final overview = await stats.overviewForPlan(plan);

    expect(overview.totalCount, 1);
    expect(overview.learnedCount, 1);
    expect(overview.dueCount, 0);
    expect(overview.completedDayCount, 1);
    expect(overview.completion, 1);
  });

  test(
    'one canonical word shared by sources shares card and question progress',
    () async {
      final meetingQuestion = _question(
        'source-a.general',
        stem: 'Translate meeting.',
        answers: const ['meeting'],
      );
      await importPack(
        _pack('source.a', [
          _word(
            id: 'meeting-a',
            headword: 'meeting',
            questions: _sharedMeetingQuestions('meeting-a'),
          ),
        ]),
      );
      await importPack(
        _pack('source.b', [
          _word(
            id: 'meeting-b',
            headword: ' meeting ',
            questions: _sharedMeetingQuestions('meeting-b'),
          ),
        ]),
      );
      final plan = await savePlan();
      final matches = await library.matchingWords(plan);

      expect(matches, hasLength(1));
      expect(matches.single.key, _key('meeting'));
      expect(matches.single.sources, hasLength(2));
      expect(matches.single.questions, hasLength(3));
      expect(
        matches.single.questions.map((question) => question.id),
        contains(canonicalQuestionKey(meetingQuestion)),
      );

      final day = await study.loadOrCreateDay(plan: plan, clock: clock);
      expect(day.items, hasLength(1));
      final word = day.items.single.word;
      final result = await answerQuestion(
        plan,
        word,
        word.questions.first,
        localDate: day.localDate,
        answeredAt: _t0.add(const Duration(minutes: 2)),
      );

      expect(result.correct, isTrue);
      expect(result.wordComplete, isFalse);
      final progress = await db.select(db.questionProgress).get();
      expect(progress, hasLength(1));
      expect(progress.single.canonicalWordKey, _key('meeting'));
      expect(progress.single.canonicalQuestionKey, word.questions.first.id);
      expect(await db.select(db.attempts).get(), hasLength(1));
      expect(await db.select(db.learningCards).get(), hasLength(1));
    },
  );

  test(
    'review events survive deleting the only source that introduced them',
    () async {
      await importPack(
        _pack('source.deleted', [_word(id: 'meeting', headword: 'meeting')]),
      );
      final plan = await savePlan();
      final day = await study.loadOrCreateDay(plan: plan, clock: clock);
      final word = day.items.single.word;
      await completeWord(
        plan,
        word,
        localDate: day.localDate,
        startedAt: _t0.add(const Duration(minutes: 2)),
      );

      await library.deleteSource('source.deleted');

      expect(await library.matchingWords(plan), isEmpty);
      expect(
        (await library.historyForCanonicalWord(_key('meeting'))).length,
        4,
      );
      expect(await study.eventsForWord(plan.id, _key('meeting')), hasLength(1));
    },
  );

  test(
    'a review becoming due later in the day waits for the next local day',
    () async {
      await importPack(
        _pack('source.frozen', [_word(id: 'later', headword: 'later')]),
      );
      final plan = await savePlan();
      final first = await study.loadOrCreateDay(plan: plan, clock: clock);
      await completeWord(
        plan,
        first.items.single.word,
        localDate: first.localDate,
        startedAt: _t0.add(const Duration(minutes: 2)),
      );
      await (db.update(
        db.learningCards,
      )..where((row) => row.canonicalWordKey.equals(_key('later')))).write(
        LearningCardsCompanion(
          dueDate: Value(_t0.add(const Duration(hours: 4))),
        ),
      );

      final sameDay = await study.loadOrCreateDay(
        plan: plan,
        clock: FixedLearningClock(_t0.add(const Duration(hours: 5))),
      );
      expect(sameDay.reviewItems, isEmpty);
      expect(sameDay.items.single.item.status, DailyItemStatus.done);

      final nextDay = await study.loadOrCreateDay(
        plan: plan,
        clock: FixedLearningClock(_t0.add(const Duration(days: 1))),
      );
      expect(nextDay.reviewItems, hasLength(1));
      expect(nextDay.reviewItems.single.wordKey, _key('later'));
    },
  );

  test('an explicitly generated empty day stays frozen', () async {
    await importPack(
      _pack('source.void', [_word(id: 'seed', headword: 'seed')]),
    );
    final plan = await savePlan();
    // Deleting the only selected material empties the plan scope.
    await library.deleteSource('source.void');
    final morning = await study.loadOrCreateDay(plan: plan, clock: clock);
    expect(morning.items, isEmpty);
    final syncRows = await db.select(db.syncState).get();
    final markers = syncRows
        .where(
          (row) => row.key.startsWith('local_learning.daily_queue_generated.'),
        )
        .toList(growable: false);
    expect(markers, hasLength(1));

    await importPack(
      _pack('source.empty-day', [_word(id: 'meeting', headword: 'meeting')]),
    );
    await study.reconcileTodayForPlan(plan, _t0.add(const Duration(hours: 1)));
    final midday = await study.loadOrCreateDay(
      plan: plan,
      clock: FixedLearningClock(_t0.add(const Duration(hours: 2))),
    );
    expect(midday.items, isEmpty);

    // New materials never join automatically, even on a fresh day.
    final tomorrow = await study.loadOrCreateDay(
      plan: plan,
      clock: FixedLearningClock(_t0.add(const Duration(days: 1))),
    );
    expect(tomorrow.items, isEmpty);

    // Only saving the plan with the new material admits the word.
    final expanded = await savePlan();
    final expandedDay = await study.loadOrCreateDay(
      plan: expanded,
      clock: FixedLearningClock(_t0.add(const Duration(days: 1, hours: 1))),
    );
    expect(expandedDay.items, hasLength(1));
  });

  test('ratedAt makes a repeated daily rating idempotent', () async {
    await importPack(
      _pack('source.rating-idempotent', [
        _word(id: 'meeting', headword: 'meeting'),
      ]),
    );
    final plan = await savePlan();
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    final word = day.items.single.word;
    final firstAt = _t0.add(const Duration(minutes: 2));

    final first = await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.good,
      reviewedAt: firstAt,
      localDate: day.localDate,
    );
    final repeated = await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.again,
      reviewedAt: firstAt.add(const Duration(minutes: 3)),
      localDate: day.localDate,
    );

    expect(repeated.event.id, first.event.id);
    expect(await db.select(db.reviewEvents).get(), hasLength(1));
    final item = (await study.loadOrCreateDay(
      plan: plan,
      clock: clock,
    )).items.single;
    expect(item.item.status, DailyItemStatus.pending);
    expect(item.item.ratedAt, firstAt);
  });

  test('card replay uses canonical keys and is deterministic', () async {
    await importPack(
      _pack('source.replay', [_word(id: 'meeting', headword: 'meeting')]),
    );
    final plan = await savePlan();
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    final word = day.items.single.word;
    final live = await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.good,
      reviewedAt: _t0.add(const Duration(minutes: 2)),
    );

    await study.rebuildCardsFromEvents();
    final replay = await study.loadCard(plan.id, word.key);

    expect(replay, isNotNull);
    expect(replay!.wordId, word.key);
    expect(replay.due, live.card.due);
    expect(replay.stability, live.card.stability);
    expect(replay.difficulty, live.card.difficulty);
    expect(replay.state, live.card.state);
  });

  test(
    'all questions must pass before the canonical daily item is done',
    () async {
      await importPack(
        _pack('source.questions', [
          _word(
            id: 'meeting',
            headword: 'meeting',
            questions: [
              _question(
                'meeting.general',
                stem: 'Translate meeting.',
                answers: const ['meeting'],
              ),
              _question(
                'meeting.base',
                stem: 'Write the base form: ___',
                type: LearningQuestionType.fillBlank,
                formKey: 'base',
                answers: const ['meeting'],
              ),
              _question(
                'meeting.base.two',
                stem: 'Spell the base form: ___',
                type: LearningQuestionType.dictation,
                formKey: 'base',
                answers: const ['meeting'],
              ),
            ],
          ),
        ]),
      );
      final plan = await savePlan();
      final day = await study.loadOrCreateDay(plan: plan, clock: clock);
      final word = day.items.single.word;

      await study.rate(
        plan: plan,
        canonicalWordKey: word.key,
        rating: LearningRating.good,
        reviewedAt: _t0.add(const Duration(minutes: 2)),
        localDate: day.localDate,
      );
      final first = await answerQuestion(
        plan,
        word,
        word.questions[1],
        localDate: day.localDate,
        answeredAt: _t0.add(const Duration(minutes: 3)),
      );
      expect(first.wordComplete, isFalse);
      expect(
        (await study.loadOrCreateDay(
          plan: plan,
          clock: clock,
        )).items.single.item.status,
        DailyItemStatus.pending,
      );
      final firstProgress =
          await (db.select(db.questionProgress)..where(
                (row) => row.canonicalQuestionKey.equals(word.questions[1].id),
              ))
              .getSingle();
      expect(
        firstProgress.passedAt.toUtc(),
        _t0.add(const Duration(minutes: 3)),
      );

      final second = await answerQuestion(
        plan,
        word,
        word.questions[2],
        localDate: day.localDate,
        answeredAt: _t0.add(const Duration(minutes: 4)),
      );
      expect(second.wordComplete, isFalse);
      final third = await answerQuestion(
        plan,
        word,
        word.questions[0],
        localDate: day.localDate,
        answeredAt: _t0.add(const Duration(minutes: 5)),
      );
      expect(third.wordComplete, isTrue);
      final done = (await study.loadOrCreateDay(
        plan: plan,
        clock: clock,
      )).items.single;
      expect(done.item.status, DailyItemStatus.done);
      expect(done.item.ratedAt, _t0.add(const Duration(minutes: 2)));

      await answerQuestion(
        plan,
        word,
        word.questions[1],
        localDate: day.localDate,
        answeredAt: _t0.add(const Duration(minutes: 10)),
      );
      final repeated = (await study.loadOrCreateDay(
        plan: plan,
        clock: clock,
      )).items.single;
      expect(repeated.item.ratedAt, _t0.add(const Duration(minutes: 2)));
      final repeatedProgress =
          await (db.select(db.questionProgress)..where(
                (row) => row.canonicalQuestionKey.equals(word.questions[1].id),
              ))
              .getSingle();
      expect(repeatedProgress.passedAt, firstProgress.passedAt);
      expect(await db.select(db.attempts).get(), hasLength(4));
    },
  );

  test('submitAnswer completes against current-plan questions only', () async {
    await importPack(
      _pack('source.answer.a', [
        _word(
          id: 'answer.a',
          headword: 'shared',
          definitions: const ['n.A'],
          questions: _scopedReviewQuestions('A', 'shared'),
        ),
      ]),
    );
    await importPack(
      _pack('source.answer.b', [
        _word(
          id: 'answer.b',
          headword: 'shared',
          definitions: const ['n.B'],
          questions: _scopedReviewQuestions('B', 'shared'),
        ),
      ]),
    );
    final plan = await savePlan(
      materialIds: ['source.answer.a'],
      dailyNewCount: 1,
    );
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    final word = day.items.single.word;
    await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.good,
      reviewedAt: _t0.add(const Duration(minutes: 1)),
      localDate: day.localDate,
    );

    AnswerWriteResult? result;
    for (var index = 0; index < word.questions.length; index++) {
      result = await answerQuestion(
        plan,
        word,
        word.questions[index],
        localDate: day.localDate,
        answeredAt: _t0.add(Duration(minutes: index + 2)),
      );
    }

    expect(result!.wordComplete, isTrue);
  });

  test(
    'wrong submissions remain immutable attempts and pass nothing',
    () async {
      await importPack(
        _pack('source.wrong', [_word(id: 'meeting', headword: 'meeting')]),
      );
      final plan = await savePlan();
      final day = await study.loadOrCreateDay(plan: plan, clock: clock);
      final word = day.items.single.word;

      for (var index = 0; index < 3; index++) {
        final result = await study.submitAnswer(
          plan: plan,
          canonicalWordKey: word.key,
          canonicalQuestionKey: word.questions.first.id,
          localDate: day.localDate,
          answerText: 'wrong$index',
          answeredAt: _t0.add(Duration(minutes: index + 2)),
        );
        expect(result.correct, isFalse);
        expect(result.questionPassed, isFalse);
      }

      expect(await db.select(db.attempts).get(), hasLength(3));
      expect(await db.select(db.questionProgress).get(), isEmpty);
    },
  );

  test('beginLearningWord moves card to initial check idempotently', () async {
    final seeded = await seedNewWord();

    final first = await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    expect(first.learningStage, LearningWordStage.initialCheck);
    expect(first.learningCorrectCount, 0);
    expect(first.learningWrongStreak, 0);
    expect(first.learningRelearnCount, 0);

    final repeated = await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 2)),
    );
    expect(repeated.learningStage, LearningWordStage.initialCheck);
    expect(repeated.learningRelearnCount, 0);
  });

  test('choice answer result carries the selected option index', () async {
    final seeded = await seedNewWord();
    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    final choice = filterStudyQuestions(seeded.word).questions
        .firstWhere((question) => question.type == LearningQuestionType.choice);
    final wrongIndex =
        (choice.options.indexOf(choice.answers.first) + 1) %
        choice.options.length;
    final result = await study.submitLearningAnswer(
      plan: seeded.plan,
      canonicalWordKey: seeded.word.key,
      canonicalQuestionKey: choice.id,
      localDate: seeded.item.localDate,
      optionIndex: wrongIndex,
      answeredAt: _t0.add(const Duration(minutes: 2)),
    );
    expect(result.correct, isFalse);
    expect(result.selectedOptionIndex, wrongIndex);
  });

  test(
    'first wrong keeps count, second consecutive wrong resets to relearn',
    () async {
      final seeded = await seedNewWord();
      await study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 1)),
      );

      final first = await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 2)),
        correct: false,
      );
      expect(first.item.learningCorrectCount, 0);
      expect(first.item.learningWrongStreak, 1);
      expect(first.item.learningStage, LearningWordStage.afterInitialCheck);

      final interleaved = await study.completeInitialInterleave(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 3)),
      );
      expect(interleaved.learningStage, LearningWordStage.practice);

      final second = await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 4)),
        correct: false,
      );
      expect(second.item.learningCorrectCount, 0);
      expect(second.item.learningWrongStreak, 0);
      expect(second.item.learningStage, LearningWordStage.relearn);

      final relearned = await study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 5)),
      );
      expect(relearned.learningStage, LearningWordStage.initialCheck);
      expect(relearned.learningCorrectCount, 0);
      expect(relearned.learningWrongStreak, 0);
      expect(relearned.learningRelearnCount, 1);

      final repeatedBegin = await study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 6)),
      );
      expect(repeatedBegin.learningStage, LearningWordStage.initialCheck);
      expect(repeatedBegin.learningRelearnCount, 1);
    },
  );

  test('beginLearningWord rejects non-card learning states', () async {
    final seeded = await seedNewWord(source: 'source.learning-invalid-begin');
    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 2)),
      correct: false,
    );

    await expectLater(
      study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 3)),
      ),
      throwsStateError,
    );

    await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 4)),
    );
    await expectLater(
      study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 5)),
      ),
      throwsStateError,
    );
  });

  test(
    'learning answers reject card and relearn stages before writing attempts',
    () async {
      final seeded = await seedNewWord(source: 'source.learning-answer-gate');
      final question = seeded.word.questions.first;
      Future<AnswerWriteResult> answer() => study.submitLearningAnswer(
        plan: seeded.plan,
        canonicalWordKey: seeded.word.key,
        canonicalQuestionKey: question.id,
        localDate: seeded.item.localDate,
        answerText: question.answers.first,
        answeredAt: _t0.add(const Duration(minutes: 1)),
      );

      await expectLater(answer(), throwsStateError);
      expect(await db.select(db.attempts).get(), isEmpty);

      await study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 2)),
      );
      await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 3)),
        correct: false,
      );
      await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 4)),
        correct: false,
      );
      final relearn = await study.loadOrCreateDay(
        plan: seeded.plan,
        clock: clock,
      );
      expect(
        relearn.items.single.item.learningStage,
        LearningWordStage.relearn,
      );
      expect(await db.select(db.attempts).get(), hasLength(2));

      await expectLater(answer(), throwsStateError);
      expect(await db.select(db.attempts).get(), hasLength(2));
    },
  );

  test('a correct answer clears the consecutive-wrong streak', () async {
    final seeded = await seedNewWord();
    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 2)),
      correct: false,
    );
    await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 3)),
    );

    final correct = await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 4)),
    );

    expect(correct.item.learningCorrectCount, 1);
    expect(correct.item.learningWrongStreak, 0);
    expect(correct.item.learningStage, LearningWordStage.practice);
    expect(correct.item.status, DailyItemStatus.pending);
  });

  test(
    'three non-dictation correct answers without dictation stay pending',
    () async {
      final seeded = await seedNewWord();
      await study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 1)),
      );

      final first = await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 2)),
      );
      expect(first.item.learningCorrectCount, 1);
      expect(first.item.learningStage, LearningWordStage.afterInitialCheck);
      expect(await db.select(db.reviewEvents).get(), isEmpty);

      await study.completeInitialInterleave(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 3)),
      );
      final second = await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 4)),
      );
      expect(second.item.learningCorrectCount, 2);

      final third = await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 5)),
      );

      expect(third.correct, isTrue);
      expect(third.wordComplete, isFalse);
      expect(third.item.learningCorrectCount, 3);
      expect(third.item.learningDictationPassedAt, isNull);
      expect(third.item.status, DailyItemStatus.pending);
      expect(third.item.ratedAt, isNull);
      expect(await db.select(db.reviewEvents).get(), isEmpty);
    },
  );

  test('dictation pass plus three non-dictation answers completes on fourth success', () async {
    final seeded = await seedNewWord();
    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    final dictation = filterStudyQuestions(seeded.word).questions.firstWhere(
      (question) => question.type == LearningQuestionType.dictation,
    );

    final dictationPassed = await study.submitLearningAnswer(
      plan: seeded.plan,
      canonicalWordKey: seeded.word.key,
      canonicalQuestionKey: dictation.id,
      presentedQuestion: dictation,
      localDate: seeded.item.localDate,
      answerText: dictation.answers.first,
      answeredAt: _t0.add(const Duration(minutes: 2)),
    );
    expect(dictationPassed.item.learningCorrectCount, 0);
    expect(
      dictationPassed.item.learningDictationPassedAt,
      _t0.add(const Duration(minutes: 2)),
    );
    expect(dictationPassed.item.status, DailyItemStatus.pending);

    await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 3)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 4)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 5)),
    );
    final masteryAt = _t0.add(const Duration(minutes: 6));
    final mastery = await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: masteryAt,
    );

    expect(mastery.item.learningCorrectCount, 3);
    expect(mastery.item.status, DailyItemStatus.done);
    expect(mastery.item.ratedAt, masteryAt);
    expect(mastery.wordComplete, isTrue);
    final events = await db.select(db.reviewEvents).get();
    expect(events, hasLength(1));
    expect(events.single.rating, LearningRating.good.wire);
    expect(await db.select(db.attempts).get(), hasLength(4));
  });

  test(
    'second consecutive learning wrong creates relearn and clears dictation',
    () async {
      final seeded = await seedNewWord();
      await study.beginLearningWord(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 1)),
      );
      final dictation = filterStudyQuestions(seeded.word).questions.firstWhere(
        (question) => question.type == LearningQuestionType.dictation,
      );
      final passed = await study.submitLearningAnswer(
        plan: seeded.plan,
        canonicalWordKey: seeded.word.key,
        canonicalQuestionKey: dictation.id,
        presentedQuestion: dictation,
        localDate: seeded.item.localDate,
        answerText: dictation.answers.first,
        answeredAt: _t0.add(const Duration(minutes: 2)),
      );
      expect(passed.item.learningDictationPassedAt, isNotNull);

      await study.completeInitialInterleave(
        planId: seeded.plan.id,
        localDate: seeded.item.localDate,
        canonicalWordKey: seeded.word.key,
        changedAt: _t0.add(const Duration(minutes: 3)),
      );
      final ordinary = await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 4)),
      );
      expect(ordinary.item.learningCorrectCount, 1);

      await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 5)),
        correct: false,
      );
      final relearn = await answerLearning(
        seeded.plan,
        seeded.word,
        localDate: seeded.item.localDate,
        answeredAt: _t0.add(const Duration(minutes: 6)),
        correct: false,
      );

      expect(relearn.item.learningStage, LearningWordStage.relearn);
      expect(relearn.item.learningCorrectCount, 0);
      expect(relearn.item.learningWrongStreak, 0);
      expect(relearn.item.learningDictationPassedAt, isNull);
      expect(relearn.item.status, DailyItemStatus.pending);
    },
  );

  for (final missedOnce in [false, true]) {
    test(
      'new-word completion uses all answers (missed: $missedOnce)',
      () async {
        final seeded = await seedNewWord();
        await study.beginLearningWord(
          planId: seeded.plan.id,
          localDate: seeded.item.localDate,
          canonicalWordKey: seeded.word.key,
          changedAt: _t0.add(const Duration(minutes: 1)),
        );

        final dictation = filterStudyQuestions(seeded.word).questions
            .firstWhere(
              (question) => question.type == LearningQuestionType.dictation,
            );
        await study.submitLearningAnswer(
          plan: seeded.plan,
          canonicalWordKey: seeded.word.key,
          canonicalQuestionKey: dictation.id,
          presentedQuestion: dictation,
          localDate: seeded.item.localDate,
          answerText: dictation.answers.first,
          answeredAt: _t0.add(const Duration(minutes: 2)),
        );

        await study.completeInitialInterleave(
          planId: seeded.plan.id,
          localDate: seeded.item.localDate,
          canonicalWordKey: seeded.word.key,
          changedAt: _t0.add(const Duration(minutes: 3)),
        );
        if (missedOnce) {
          await answerLearning(
            seeded.plan,
            seeded.word,
            localDate: seeded.item.localDate,
            answeredAt: _t0.add(const Duration(minutes: 3, seconds: 30)),
            correct: false,
          );
        }
        final first = await answerLearning(
          seeded.plan,
          seeded.word,
          localDate: seeded.item.localDate,
          answeredAt: _t0.add(const Duration(minutes: 4)),
        );
        expect(first.item.learningCorrectCount, 1);
        expect(await db.select(db.reviewEvents).get(), isEmpty);

        final second = await answerLearning(
          seeded.plan,
          seeded.word,
          localDate: seeded.item.localDate,
          answeredAt: _t0.add(const Duration(minutes: 5)),
        );
        expect(second.item.learningCorrectCount, 2);
        final masteryAt = _t0.add(const Duration(minutes: 6));
        final third = await answerLearning(
          seeded.plan,
          seeded.word,
          localDate: seeded.item.localDate,
          answeredAt: masteryAt,
        );

        expect(third.correct, isTrue);
        expect(third.questionPassed, isTrue);
        expect(third.wordComplete, isTrue);
        expect(third.item.planId, seeded.plan.id);
        expect(third.item.localDate, seeded.item.localDate);
        expect(third.item.canonicalWordKey, seeded.word.key);
        expect(third.item.createdAt, seeded.item.createdAt);
        expect(third.item.learningCorrectCount, 3);
        expect(third.item.status, DailyItemStatus.done);
        expect(third.item.ratedAt, masteryAt);
        final events = await db.select(db.reviewEvents).get();
        expect(events, hasLength(1));
        expect(
          events.single.rating,
          missedOnce ? LearningRating.hard.wire : LearningRating.good.wire,
        );
        expect(events.single.algorithmVersion, dailyFsrsAlgorithmVersion);
        expect(
          await db.select(db.attempts).get(),
          hasLength(missedOnce ? 5 : 4),
        );

        final tomorrow = await study.loadOrCreateDay(
          plan: seeded.plan,
          clock: FixedLearningClock(masteryAt.add(const Duration(days: 1))),
        );
        expect(tomorrow.reviewItems, hasLength(missedOnce ? 1 : 0));
        if (!missedOnce) {
          final dayTwo = await study.loadOrCreateDay(
            plan: seeded.plan,
            clock: FixedLearningClock(masteryAt.add(const Duration(days: 2))),
          );
          expect(dayTwo.reviewItems, isEmpty);
          final dayThree = await study.loadOrCreateDay(
            plan: seeded.plan,
            clock: FixedLearningClock(masteryAt.add(const Duration(days: 3))),
          );
          expect(dayThree.reviewItems.single.wordKey, seeded.word.key);
        }
      },
    );
  }

  test('mastery after relearn writes one Hard review event', () async {
    final seeded = await seedNewWord(source: 'source.learning-hard');
    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 2)),
      correct: false,
    );
    await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 3)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 4)),
      correct: false,
    );
    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 5)),
    );

    final dictation = filterStudyQuestions(seeded.word).questions.firstWhere(
      (question) => question.type == LearningQuestionType.dictation,
    );
    await study.submitLearningAnswer(
      plan: seeded.plan,
      canonicalWordKey: seeded.word.key,
      canonicalQuestionKey: dictation.id,
      presentedQuestion: dictation,
      localDate: seeded.item.localDate,
      answerText: dictation.answers.first,
      answeredAt: _t0.add(const Duration(minutes: 6)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 7)),
    );
    await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 8)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 9)),
    );
    final mastery = await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 10)),
    );

    expect(mastery.item.status, DailyItemStatus.done);
    final events = await db.select(db.reviewEvents).get();
    expect(events, hasLength(1));
    expect(events.single.rating, LearningRating.hard.wire);
  });

  test('legacy ratedAt completion does not append a review event', () async {
    final seeded = await seedNewWord(source: 'source.learning-legacy-rating');
    final legacyRatedAt = _t0.add(const Duration(hours: 1));
    await study.rate(
      plan: seeded.plan,
      canonicalWordKey: seeded.word.key,
      rating: LearningRating.good,
      reviewedAt: legacyRatedAt,
    );
    await (db.update(db.dailyItems)
          ..where((row) => row.canonicalWordKey.equals(seeded.word.key)))
        .write(DailyItemsCompanion(ratedAt: Value(legacyRatedAt)));

    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    final dictation = filterStudyQuestions(seeded.word).questions.firstWhere(
      (question) => question.type == LearningQuestionType.dictation,
    );
    await study.submitLearningAnswer(
      plan: seeded.plan,
      canonicalWordKey: seeded.word.key,
      canonicalQuestionKey: dictation.id,
      presentedQuestion: dictation,
      localDate: seeded.item.localDate,
      answerText: dictation.answers.first,
      answeredAt: _t0.add(const Duration(minutes: 2)),
    );
    await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 3)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 4)),
    );
    await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 5)),
    );
    final mastery = await answerLearning(
      seeded.plan,
      seeded.word,
      localDate: seeded.item.localDate,
      answeredAt: _t0.add(const Duration(minutes: 6)),
    );

    expect(mastery.item.status, DailyItemStatus.done);
    expect(mastery.item.ratedAt, legacyRatedAt);
    final events = await db.select(db.reviewEvents).get();
    expect(events, hasLength(1));
    expect(events.single.reviewedAt.toUtc(), legacyRatedAt);
  });

  test('completeInitialInterleave is a no-op outside its stage', () async {
    final seeded = await seedNewWord(source: 'source.learning-noop');

    final card = await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 1)),
    );
    expect(card.learningStage, LearningWordStage.card);

    await study.beginLearningWord(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 2)),
    );
    final initial = await study.completeInitialInterleave(
      planId: seeded.plan.id,
      localDate: seeded.item.localDate,
      canonicalWordKey: seeded.word.key,
      changedAt: _t0.add(const Duration(minutes: 3)),
    );
    expect(initial.learningStage, LearningWordStage.initialCheck);
  });

  test(
    'recent review events preserve canonical keys in reverse time order',
    () async {
      await importPack(
        _pack('source.events', [
          _word(id: 'meeting', headword: 'meeting'),
          _word(id: 'travel', headword: 'travel'),
        ]),
      );
      final plan = await savePlan();
      await study.rate(
        plan: plan,
        canonicalWordKey: _key('meeting'),
        rating: LearningRating.good,
        reviewedAt: _t0.add(const Duration(minutes: 2)),
      );
      await study.rate(
        plan: plan,
        canonicalWordKey: _key('travel'),
        rating: LearningRating.hard,
        reviewedAt: _t0.add(const Duration(minutes: 4)),
      );

      final events = await stats.recentReviewEvents(plan.id);

      expect(events.map((event) => event.wordId), [
        _key('travel'),
        _key('meeting'),
      ]);
      expect(events.first.rating, LearningRating.hard);
    },
  );

  test('same-timestamp ratings replay in their recorded sequence', () async {
    await importPack(
      _pack('source.same-time', [_word(id: 'meeting', headword: 'meeting')]),
    );
    final plan = await savePlan();
    final reviewedAt = _t0.add(const Duration(minutes: 3));
    await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.good,
      reviewedAt: reviewedAt,
    );
    final live = await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.again,
      reviewedAt: reviewedAt,
    );

    await (db.update(
      db.reviewEvents,
    )..where((row) => row.totalReviews.equals(1))).write(
      const ReviewEventsCompanion(
        id: Value('ffffffff-ffff-4fff-8fff-ffffffffffff'),
      ),
    );
    await (db.update(
      db.reviewEvents,
    )..where((row) => row.totalReviews.equals(2))).write(
      const ReviewEventsCompanion(
        id: Value('00000000-0000-4000-8000-000000000000'),
      ),
    );

    await study.rebuildCardsFromEvents();
    final replay = await study.loadCard(plan.id, _key('meeting'));

    expect(replay, isNotNull);
    expect(replay!.due, live.card.due);
    expect(replay.stability, live.card.stability);
    expect(replay.difficulty, live.card.difficulty);
    expect(replay.state, live.card.state);
    expect(replay.learningStepIndex, live.card.learningStepIndex);
    expect(replay.reps, live.card.reps);
  });

  test('chronological replay orders interleaved canonical events', () async {
    await importPack(
      _pack('source.chronological', [
        _word(id: 'meeting', headword: 'meeting'),
        _word(id: 'travel', headword: 'travel'),
      ]),
    );
    final plan = await savePlan();
    final eight = _t0;
    final nine = _t0.add(const Duration(hours: 1));
    final ten = _t0.add(const Duration(hours: 2));
    final twelve = _t0.add(const Duration(hours: 4));

    await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.good,
      reviewedAt: eight,
    );
    await study.rate(
      plan: plan,
      canonicalWordKey: _key('travel'),
      rating: LearningRating.good,
      reviewedAt: nine,
    );
    await study.rate(
      plan: plan,
      canonicalWordKey: _key('travel'),
      rating: LearningRating.hard,
      reviewedAt: ten,
    );
    await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.good,
      reviewedAt: twelve,
    );

    final ordered = await study.reviewEventsForReplay(
      order: ReviewReplayOrder.chronological,
    );

    expect(ordered.map((event) => event.reviewedAt), [
      eight,
      nine,
      ten,
      twelve,
    ]);
  });

  test('a lapse moves the canonical card to relearning', () async {
    await importPack(
      _pack('source.lapse', [_word(id: 'meeting', headword: 'meeting')]),
    );
    final plan = await savePlan();
    await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.good,
      reviewedAt: _t0.add(const Duration(minutes: 2)),
    );
    final graduated = await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.good,
      reviewedAt: _t0.add(const Duration(minutes: 12)),
    );
    expect(graduated.card.state, LearningCardState.review);
    expect(graduated.card.learningStepIndex, isNull);

    final lapsed = await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.again,
      reviewedAt: _t0.add(const Duration(minutes: 22)),
    );

    expect(lapsed.card.state, LearningCardState.relearning);
    expect(lapsed.card.lapses, 1);
    expect(lapsed.event.cardPhase, LearningCardState.relearning);
  });

  test('rebuild keeps every never-reviewed canonical card', () async {
    await importPack(
      _pack('source.rebuild-new', [
        _word(id: 'meeting', headword: 'meeting'),
        _word(id: 'travel', headword: 'travel'),
      ]),
    );
    final plan = await savePlan();
    await study.loadOrCreateDay(plan: plan, clock: clock);
    await study.rate(
      plan: plan,
      canonicalWordKey: _key('meeting'),
      rating: LearningRating.good,
      reviewedAt: _t0.add(const Duration(minutes: 2)),
    );

    await study.rebuildCardsFromEvents();

    final cards = await study.cardsForPlan(plan.id);
    expect(cards.map((card) => card.wordId).toSet(), {
      _key('meeting'),
      _key('travel'),
    });
    expect(
      cards.firstWhere((card) => card.wordId == _key('meeting')).lastReview,
      isNotNull,
    );
    expect(
      cards.firstWhere((card) => card.wordId == _key('travel')).lastReview,
      isNull,
    );
  });

  test('clock maps instants to local dates and local day starts', () {
    final localClock = FixedLearningClock(DateTime.utc(2026, 10, 22, 18, 30));

    expect(localClock.nowUtc(), DateTime.utc(2026, 10, 22, 18, 30));
    expect(
      localClock.localDate(DateTime.utc(2026, 10, 22, 23, 59)),
      '2026-10-22',
    );
    expect(
      localClock.localDate(DateTime.utc(2026, 10, 23, 0, 1)),
      '2026-10-23',
    );
    expect(
      localClock.startOfLocalDay('2026-10-22'),
      DateTime.utc(2026, 10, 22),
    );
  });

  test('system clock maps calendar days through the local time zone', () {
    const localClock = SystemLearningClock();
    final instant = DateTime.utc(2024, 7, 15, 23, 30);
    final local = instant.toLocal();

    expect(
      localClock.localDate(instant),
      local.toIso8601String().substring(0, 10),
    );
    expect(
      localClock.startOfLocalDay('2024-07-15'),
      DateTime(2024, 7, 15).toUtc(),
    );
    expect(localClock.startOfLocalDay('2024-07-15').isUtc, isTrue);
  });

  test('clock honors an explicit local offset', () {
    const offset = Duration(hours: 2);
    final localClock = FixedLearningClock(
      DateTime.utc(2026, 10, 22, 23, 30),
      localOffset: offset,
    );

    expect(localClock.localDate(localClock.nowUtc()), '2026-10-23');
    expect(
      localClock.startOfLocalDay('2026-10-23'),
      DateTime.utc(2026, 10, 22, 22),
    );
  });

  test('clock rejects a malformed local date', () {
    final localClock = FixedLearningClock(_t0);

    expect(() => localClock.startOfLocalDay('2026-10-2'), throwsArgumentError);
    expect(() => localClock.startOfLocalDay('nope'), throwsArgumentError);
  });

  test('stable card ids use the plan and canonical word key', () {
    final key = _key('meeting');
    expect(stableCardId('plan.one', key), stableCardId('plan.one', key));
    expect(stableCardId('plan.one', key), isNot(stableCardId('plan.two', key)));
    expect(cardKeyFor('plan.one', key), 'plan.one/$key');
    expect(stableCardId('plan.one', key), greaterThanOrEqualTo(0));
  });
  group('two-phase review slots', () {
    Future<
      ({
        LearningPlan plan,
        DailyItem item,
        CanonicalWord word,
        String localDate,
      })
    >
    seedReviewWord() async {
      await importPack(
        _pack('source.review-phase', [
          _word(
            id: 'meeting',
            headword: 'meeting',
            questions: [
              _question(
                'meeting.general',
                stem: 'Translate meeting.',
                answers: const ['a meaning'],
              ),
              _question(
                'meeting.base',
                stem: 'Write the base form: ___',
                type: LearningQuestionType.fillBlank,
                formKey: 'base',
                answers: const ['meeting'],
              ),
              _question(
                'meeting.base.two',
                stem: 'Spell the base form: ___',
                type: LearningQuestionType.dictation,
                formKey: 'base',
                answers: const ['meeting'],
              ),
              _question(
                'meeting.base.three',
                stem: 'Spell the base form again: ___',
                type: LearningQuestionType.dictation,
                formKey: 'base',
                answers: const ['meeting'],
              ),
            ],
          ),
        ]),
      );
      final plan = await savePlan(dailyNewCount: 1);
      final first = await study.loadOrCreateDay(plan: plan, clock: clock);
      await completeWord(
        plan,
        first.items.single.word,
        localDate: first.localDate,
        startedAt: _t0.add(const Duration(minutes: 2)),
      );
      final next = await study.loadOrCreateDay(
        plan: plan,
        clock: FixedLearningClock(_t0.add(const Duration(days: 1))),
      );
      final view = next.reviewItems.single;
      return (
        plan: plan,
        item: view.item,
        word: view.word,
        localDate: next.localDate,
      );
    }

    List<LearningQuestion> dictationsOf(CanonicalWord word) => word.questions
        .where((question) => question.type == LearningQuestionType.dictation)
        .toList(growable: false);

    LearningQuestion otherOf(CanonicalWord word) => word.questions.firstWhere(
      (question) => question.type == LearningQuestionType.fillBlank,
    );

    Future<AnswerWriteResult> answerReview(
      LearningPlan plan,
      CanonicalWord word,
      ReviewQuestionSlot slot,
      LearningQuestion question, {
      required String localDate,
      required DateTime answeredAt,
      bool correct = true,
    }) {
      return study.submitReviewAnswer(
        plan: plan,
        canonicalWordKey: word.key,
        slot: slot,
        canonicalQuestionKey: question.id,
        localDate: localDate,
        answerText: correct ? question.answers.first : 'definitely wrong',
        answeredAt: answeredAt,
      );
    }

    test('review question slots persist and stay fixed', () async {
      final seeded = await seedReviewWord();
      final dictations = dictationsOf(seeded.word);
      final fill = otherOf(seeded.word);
      final now = _t0.add(const Duration(days: 1, minutes: 5));

      final chosen = await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictations.first.id,
        selectedAt: now,
      );
      expect(chosen.reviewDictationQuestionKey, dictations.first.id);

      final again = await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictations.first.id,
        selectedAt: now,
      );
      expect(again.reviewDictationQuestionKey, dictations.first.id);

      final other = await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.other,
        canonicalQuestionKey: fill.id,
        selectedAt: now,
      );
      expect(other.reviewOtherQuestionKey, fill.id);
      expect(other.reviewDictationQuestionKey, dictations.first.id);
    });

    test('a passed review slot cannot be replaced', () async {
      final seeded = await seedReviewWord();
      final dictations = dictationsOf(seeded.word);
      final now = _t0.add(const Duration(days: 1, minutes: 5));
      await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictations.first.id,
        selectedAt: now,
      );
      final passed = await answerReview(
        seeded.plan,
        seeded.word,
        ReviewQuestionSlot.dictation,
        dictations.first,
        localDate: seeded.localDate,
        answeredAt: now.add(const Duration(minutes: 1)),
      );
      expect(passed.item.reviewDictationPassedAt, isNotNull);

      await expectLater(
        study.saveReviewQuestion(
          planId: seeded.plan.id,
          localDate: seeded.localDate,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: dictations.last.id,
          replace: true,
          selectedAt: now.add(const Duration(minutes: 2)),
        ),
        throwsStateError,
      );

      final stored = (await db.select(db.dailyItems).get()).singleWhere(
        (row) =>
            row.planId == seeded.plan.id &&
            row.localDate == seeded.localDate &&
            row.canonicalWordKey == seeded.word.key,
      );
      expect(stored.reviewDictationQuestionKey, dictations.first.id);
      expect(
        stored.reviewDictationPassedAt?.toUtc(),
        passed.item.reviewDictationPassedAt?.toUtc(),
      );
    });

    test('wrong review answer requeues without passing', () async {
      final seeded = await seedReviewWord();
      final dictation = dictationsOf(seeded.word).first;
      final now = _t0.add(const Duration(days: 1, minutes: 5));
      await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictation.id,
        selectedAt: now,
      );
      final attemptsBefore = await db.select(db.attempts).get();

      final result = await answerReview(
        seeded.plan,
        seeded.word,
        ReviewQuestionSlot.dictation,
        dictation,
        localDate: seeded.localDate,
        answeredAt: now.add(const Duration(minutes: 1)),
        correct: false,
      );

      expect(result.correct, isFalse);
      expect(result.item.reviewDictationPassedAt, isNull);
      expect(result.item.reviewWrongCount, 1);
      expect(result.item.status, DailyItemStatus.pending);
      expect(
        await db.select(db.attempts).get(),
        hasLength(attemptsBefore.length + 1),
      );
    });

    for (final (misses, rating) in [
      (1, LearningRating.hard),
      (2, LearningRating.again),
    ]) {
      test(
        'both review slots complete with ${rating.wire} after $misses misses',
        () async {
          final seeded = await seedReviewWord();
          final dictation = dictationsOf(seeded.word).first;
          final fill = otherOf(seeded.word);
          final now = _t0.add(const Duration(days: 1, minutes: 5));
          await study.saveReviewQuestion(
            planId: seeded.plan.id,
            localDate: seeded.localDate,
            canonicalWordKey: seeded.word.key,
            slot: ReviewQuestionSlot.dictation,
            canonicalQuestionKey: dictation.id,
            selectedAt: now,
          );
          await study.saveReviewQuestion(
            planId: seeded.plan.id,
            localDate: seeded.localDate,
            canonicalWordKey: seeded.word.key,
            slot: ReviewQuestionSlot.other,
            canonicalQuestionKey: fill.id,
            selectedAt: now,
          );

          for (var index = 0; index < misses; index++) {
            await answerReview(
              seeded.plan,
              seeded.word,
              ReviewQuestionSlot.dictation,
              dictation,
              localDate: seeded.localDate,
              answeredAt: now.add(Duration(seconds: index + 1)),
              correct: false,
            );
          }
          final dictationResult = await answerReview(
            seeded.plan,
            seeded.word,
            ReviewQuestionSlot.dictation,
            dictation,
            localDate: seeded.localDate,
            answeredAt: now.add(const Duration(minutes: 2)),
          );
          expect(dictationResult.item.status, DailyItemStatus.pending);
          final finalResult = await answerReview(
            seeded.plan,
            seeded.word,
            ReviewQuestionSlot.other,
            fill,
            localDate: seeded.localDate,
            answeredAt: now.add(const Duration(minutes: 3)),
          );

          expect(finalResult.item.status, DailyItemStatus.done);
          expect(finalResult.item.reviewDictationPassedAt, isNotNull);
          expect(finalResult.item.reviewOtherPassedAt, isNotNull);
          final events = await db.select(db.reviewEvents).get();
          expect(events, hasLength(2));
          expect(events.last.rating, rating.wire);
          expect(events.first.algorithmVersion, fsrsAlgorithmVersion);
          expect(events.last.algorithmVersion, dailyFsrsAlgorithmVersion);
          final live = await study.loadCard(seeded.plan.id, seeded.word.key);
          await study.rebuildCardsFromEvents();
          final replayed = await study.loadCard(
            seeded.plan.id,
            seeded.word.key,
          );
          expect(replayed!.due, live!.due);
          expect(replayed.state, live.state);
          expect(replayed.stability, live.stability);
        },
      );
    }

    test('both review slots correct first try rate Good', () async {
      final seeded = await seedReviewWord();
      final dictation = dictationsOf(seeded.word).first;
      final fill = otherOf(seeded.word);
      final now = _t0.add(const Duration(days: 1, minutes: 5));
      await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictation.id,
        selectedAt: now,
      );
      await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.other,
        canonicalQuestionKey: fill.id,
        selectedAt: now,
      );

      await answerReview(
        seeded.plan,
        seeded.word,
        ReviewQuestionSlot.dictation,
        dictation,
        localDate: seeded.localDate,
        answeredAt: now.add(const Duration(minutes: 1)),
      );
      final finalResult = await answerReview(
        seeded.plan,
        seeded.word,
        ReviewQuestionSlot.other,
        fill,
        localDate: seeded.localDate,
        answeredAt: now.add(const Duration(minutes: 2)),
      );

      expect(finalResult.item.status, DailyItemStatus.done);
      expect(finalResult.item.reviewWrongCount, 0);
      final events = await db.select(db.reviewEvents).get();
      expect(events, hasLength(2));
      expect(events.last.rating, LearningRating.good.wire);
    });

    test(
      'replace changes only an unpassed slot and keeps the passed slot',
      () async {
        final seeded = await seedReviewWord();
        final dictations = dictationsOf(seeded.word);
        final firstOther = otherOf(seeded.word);
        final replacementOther = seeded.word.questions.firstWhere(
          (question) =>
              question.type != LearningQuestionType.dictation &&
              question.id != firstOther.id,
        );
        final now = _t0.add(const Duration(days: 1, minutes: 5));
        await study.saveReviewQuestion(
          planId: seeded.plan.id,
          localDate: seeded.localDate,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: dictations.first.id,
          selectedAt: now,
        );
        await study.saveReviewQuestion(
          planId: seeded.plan.id,
          localDate: seeded.localDate,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.other,
          canonicalQuestionKey: firstOther.id,
          selectedAt: now,
        );
        await answerReview(
          seeded.plan,
          seeded.word,
          ReviewQuestionSlot.dictation,
          dictations.first,
          localDate: seeded.localDate,
          answeredAt: now.add(const Duration(minutes: 1)),
        );

        final replaced = await study.saveReviewQuestion(
          planId: seeded.plan.id,
          localDate: seeded.localDate,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.other,
          canonicalQuestionKey: replacementOther.id,
          replace: true,
          selectedAt: now.add(const Duration(minutes: 2)),
        );

        expect(replaced.reviewDictationQuestionKey, dictations.first.id);
        expect(replaced.reviewDictationPassedAt, isNotNull);
        expect(replaced.reviewOtherQuestionKey, replacementOther.id);
        expect(replaced.reviewOtherPassedAt, isNull);
        expect(replaced.status, DailyItemStatus.pending);
      },
    );

    test('review writes reject invalid slots, repeats and new items', () async {
      final seeded = await seedReviewWord();
      final dictations = dictationsOf(seeded.word);
      final dictation = dictations.first;
      final fill = otherOf(seeded.word);
      final now = _t0.add(const Duration(days: 1, minutes: 5));
      await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictation.id,
        selectedAt: now,
      );

      await expectLater(
        study.submitReviewAnswer(
          plan: seeded.plan,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: 'missing.question',
          localDate: seeded.localDate,
          answerText: 'meeting',
          answeredAt: now.add(const Duration(minutes: 1)),
        ),
        throwsArgumentError,
      );
      await expectLater(
        study.submitReviewAnswer(
          plan: seeded.plan,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.other,
          canonicalQuestionKey: fill.id,
          localDate: seeded.localDate,
          answerText: 'meeting',
          answeredAt: now.add(const Duration(minutes: 1)),
        ),
        throwsStateError,
      );
      await expectLater(
        study.submitReviewAnswer(
          plan: seeded.plan,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: fill.id,
          localDate: seeded.localDate,
          answerText: 'meeting',
          answeredAt: now.add(const Duration(minutes: 1)),
        ),
        throwsStateError,
      );

      await answerReview(
        seeded.plan,
        seeded.word,
        ReviewQuestionSlot.dictation,
        dictation,
        localDate: seeded.localDate,
        answeredAt: now.add(const Duration(minutes: 2)),
      );
      await expectLater(
        study.submitReviewAnswer(
          plan: seeded.plan,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: dictation.id,
          localDate: seeded.localDate,
          answerText: 'meeting',
          answeredAt: now.add(const Duration(minutes: 3)),
        ),
        throwsStateError,
      );

      await expectLater(
        study.saveReviewQuestion(
          planId: seeded.plan.id,
          localDate: seeded.localDate,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: 'missing.question',
          selectedAt: now,
        ),
        throwsArgumentError,
      );
      await expectLater(
        study.saveReviewQuestion(
          planId: seeded.plan.id,
          localDate: seeded.localDate,
          canonicalWordKey: seeded.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: dictations.last.id,
          selectedAt: now,
        ),
        throwsStateError,
      );

      final newSeed = await seedNewWord(
        source: 'source.review-new',
        id: 'travel',
      );
      await expectLater(
        study.saveReviewQuestion(
          planId: newSeed.plan.id,
          localDate: newSeed.item.localDate,
          canonicalWordKey: newSeed.word.key,
          slot: ReviewQuestionSlot.dictation,
          canonicalQuestionKey: newSeed.word.questions.first.id,
          selectedAt: now,
        ),
        throwsStateError,
      );
    });

    test('legacy ratedAt prevents a second review event', () async {
      final seeded = await seedReviewWord();
      final dictation = dictationsOf(seeded.word).first;
      final fill = otherOf(seeded.word);
      final now = _t0.add(const Duration(days: 1, minutes: 5));
      await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.dictation,
        canonicalQuestionKey: dictation.id,
        selectedAt: now,
      );
      await study.saveReviewQuestion(
        planId: seeded.plan.id,
        localDate: seeded.localDate,
        canonicalWordKey: seeded.word.key,
        slot: ReviewQuestionSlot.other,
        canonicalQuestionKey: fill.id,
        selectedAt: now,
      );
      await (db.update(db.dailyItems)
            ..where((row) => row.localDate.equals(seeded.localDate)))
          .write(DailyItemsCompanion(ratedAt: Value(now)));
      final before = (await db.select(db.reviewEvents).get()).length;

      await answerReview(
        seeded.plan,
        seeded.word,
        ReviewQuestionSlot.dictation,
        dictation,
        localDate: seeded.localDate,
        answeredAt: now.add(const Duration(minutes: 1)),
      );
      final finalResult = await answerReview(
        seeded.plan,
        seeded.word,
        ReviewQuestionSlot.other,
        fill,
        localDate: seeded.localDate,
        answeredAt: now.add(const Duration(minutes: 2)),
      );

      expect(finalResult.item.status, DailyItemStatus.done);
      expect(finalResult.item.ratedAt, now);
      expect((await db.select(db.reviewEvents).get()).length, before);
    });
  });
  test(
    'changing plan materials rebuilds the day but reordering does not',
    () async {
      await importPack(
        _pack('pack.a', [_word(id: 'alpha', headword: 'alpha')]),
      );
      await importPack(_pack('pack.b', [_word(id: 'beta', headword: 'beta')]));
      final initial = await savePlan(materialIds: ['pack.a'], dailyNewCount: 2);
      final first = await study.loadOrCreateDay(plan: initial, clock: clock);
      expect(first.newItems.single.wordKey, _key('alpha'));
      final markerKey =
          'local_learning.daily_queue_generated.'
          '${jsonEncode([initial.id, first.localDate])}';
      Future<String> markerValue() async {
        final row = await (db.select(
          db.syncState,
        )..where((row) => row.key.equals(markerKey))).getSingle();
        return row.value ?? '';
      }

      final beforeValue = await markerValue();

      // Adding a material changes the signature and rebuilds the frozen day.
      final edited = await savePlan(
        materialIds: ['pack.b', 'pack.a'],
        dailyNewCount: 2,
      );
      final rebuilt = await study.loadOrCreateDay(plan: edited, clock: clock);
      expect(rebuilt.newItems.map((item) => item.wordKey).toSet(), {
        _key('alpha'),
        _key('beta'),
      });
      final afterEditValue = await markerValue();
      expect(afterEditValue, isNot(beforeValue));

      // Reordering the same material set keeps the signature stable.
      final reordered = await savePlan(
        materialIds: ['pack.a', 'pack.b'],
        dailyNewCount: 2,
      );
      final stable = await study.loadOrCreateDay(plan: reordered, clock: clock);
      expect(
        stable.items.map((item) => item.wordKey).toSet(),
        rebuilt.items.map((item) => item.wordKey).toSet(),
      );
      expect(await markerValue(), afterEditValue);
    },
  );

  test('queue signatures distinguish case-different material IDs', () async {
    await importPack(_pack('pack.A', [_word(id: 'alpha', headword: 'alpha')]));
    await importPack(_pack('pack.a', [_word(id: 'beta', headword: 'beta')]));

    final upper = await savePlan(materialIds: ['pack.A'], dailyNewCount: 2);
    final first = await study.loadOrCreateDay(plan: upper, clock: clock);
    expect(first.newItems.single.wordKey, _key('alpha'));
    final markerKey =
        'local_learning.daily_queue_generated.'
        '${jsonEncode([upper.id, first.localDate])}';
    Future<String> markerValue() async {
      final row = await (db.select(
        db.syncState,
      )..where((row) => row.key.equals(markerKey))).getSingle();
      return row.value ?? '';
    }

    final beforeValue = await markerValue();

    // Switching to the case-different material must change the signature and
    // rebuild the frozen day.
    final lower = await savePlan(materialIds: ['pack.a'], dailyNewCount: 2);
    final rebuilt = await study.loadOrCreateDay(plan: lower, clock: clock);
    expect(rebuilt.newItems.single.wordKey, _key('beta'));
    expect(await markerValue(), isNot(beforeValue));

    // Selecting both materials produces one signature regardless of order.
    final both = await savePlan(
      materialIds: ['pack.a', 'pack.A'],
      dailyNewCount: 2,
    );
    final bothDay = await study.loadOrCreateDay(plan: both, clock: clock);
    expect(bothDay.newItems.map((item) => item.wordKey).toSet(), {
      _key('alpha'),
      _key('beta'),
    });
    final bothValue = await markerValue();

    final reordered = await savePlan(
      materialIds: ['pack.A', 'pack.a'],
      dailyNewCount: 2,
    );
    final stable = await study.loadOrCreateDay(plan: reordered, clock: clock);
    expect(
      stable.items.map((item) => item.wordKey).toSet(),
      bothDay.items.map((item) => item.wordKey).toSet(),
    );
    expect(await markerValue(), bothValue);
  });

  test('mastered words drop out of reviews and pending items', () async {
    await importPack(
      _pack('source.mastered', [
        _word(id: 'meeting', headword: 'meeting'),
        _word(id: 'travel', headword: 'travel'),
      ]),
    );
    final plan = await savePlan(dailyNewCount: 2);
    final meeting = await matchingWord('meeting');
    final travel = await matchingWord('travel');
    await addDueReviewCard(plan.id, meeting.key);

    final mastered = MasteredWordStore(db);
    await mastered.markMastered(
      canonicalWordKey: meeting.key,
      languageCode: 'en',
      masteredAt: _t0,
    );
    await study.removePendingItemsForWord(meeting.key);

    final today = await study.loadOrCreateDay(plan: plan, clock: clock);
    expect(
      today.items.where((item) => item.wordKey == meeting.key),
      isEmpty,
      reason: 'mastered word leaves both new and review items',
    );
    expect(today.newItems.map((item) => item.wordKey), contains(travel.key));

    // A mastered word must not be rescheduled on later days either.
    final tomorrow = await study.loadOrCreateDay(
      plan: plan,
      clock: FixedLearningClock(_t0.add(const Duration(days: 1))),
    );
    expect(
      tomorrow.items.where((item) => item.wordKey == meeting.key),
      isEmpty,
    );
  });

  test('mastering a word moves it into the mastered statistics', () async {
    await importPack(
      _pack('source.mastered-stats', [
        _word(id: 'meeting', headword: 'meeting'),
      ]),
    );
    final plan = await savePlan();
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    final meeting = await matchingWord('meeting');

    // The session master action: global mark, then pending items dropped.
    await MasteredWordStore(db).markMastered(
      canonicalWordKey: meeting.key,
      languageCode: meeting.languageCode,
      masteredAt: _t0.add(const Duration(minutes: 1)),
    );
    await study.removePendingItemsForWord(meeting.key);

    final overview = await stats.overviewForPlan(plan);
    expect(overview.totalCount, 1, reason: 'mastered words stay in scope');
    expect(overview.masteredCount, 1);
    expect(overview.learnedCount, 1);
    expect(overview.dueCount, 0, reason: 'mastered words are never due');

    // The stats scope still contains the mastered word for the word list.
    final scope = await library.matchingWordsIncludingMastered(plan);
    expect(scope.map((word) => word.key), contains(meeting.key));

    // Scheduling still keeps the mastered word out of the daily queue.
    final nextDay = await study.loadOrCreateDay(
      plan: plan,
      clock: FixedLearningClock(_t0.add(const Duration(days: 1))),
    );
    expect(nextDay.items.where((item) => item.wordKey == meeting.key), isEmpty);
    expect(day.localDate, isNotEmpty);
  });
  test('unmarking a mastered word restores it to the daily queue', () async {
    await importPack(
      _pack('source.unmaster', [
        _word(id: 'meeting', headword: 'meeting'),
        _word(id: 'travel', headword: 'travel'),
      ]),
    );
    final plan = await savePlan(dailyNewCount: 2);
    final day = await study.loadOrCreateDay(plan: plan, clock: clock);
    final meeting = await matchingWord('meeting');

    // Mastering drops the word from today's queue.
    final mastered = MasteredWordStore(db);
    await mastered.markMastered(
      canonicalWordKey: meeting.key,
      languageCode: meeting.languageCode,
      masteredAt: _t0,
    );
    await study.removePendingItemsForWord(meeting.key);
    var today = await study.loadOrCreateDay(plan: plan, clock: clock);
    expect(
      today.items.map((item) => item.wordKey),
      isNot(contains(meeting.key)),
    );

    // Unmastering rebuilds the frozen day so the word returns today.
    await mastered.unmarkMastered(meeting.key);
    await study.rebuildTodayQueueForPlan(plan: plan, now: clock.nowUtc());
    today = await study.loadOrCreateDay(plan: plan, clock: clock);
    expect(today.localDate, day.localDate);
    expect(today.items.map((item) => item.wordKey), contains(meeting.key));
    expect(
      today.items.where((item) => item.item.itemType == DailyItemType.newItem),
      hasLength(2),
      reason: 'quota-aware rebuild keeps both words',
    );

    // Mastering again removes the word without touching the other word.
    await mastered.markMastered(
      canonicalWordKey: meeting.key,
      languageCode: meeting.languageCode,
      masteredAt: _t0.add(const Duration(minutes: 1)),
    );
    await study.removePendingItemsForWord(meeting.key);
    today = await study.loadOrCreateDay(plan: plan, clock: clock);
    expect(
      today.items.map((item) => item.wordKey),
      isNot(contains(meeting.key)),
    );
    expect(today.items.map((item) => item.wordKey), contains(_key('travel')));
  });
  test(
    'reactive day stream stays non-null across an atomic queue rebuild',
    () async {
      await importPack(
        _pack('source.rebuild-stream', [
          _word(id: 'meeting', headword: 'meeting'),
          _word(id: 'travel', headword: 'travel'),
        ]),
      );
      final plan = await savePlan(dailyNewCount: 2);
      final day = await study.loadOrCreateDay(plan: plan, clock: clock);
      final meeting = await matchingWord('meeting');

      final snapshots = <StudyDay?>[];
      final subscription = study
          .watchDay(plan: plan, localDate: day.localDate)
          .listen(snapshots.add);
      addTearDown(subscription.cancel);
      await pumpEventQueue();
      expect(snapshots, everyElement(isNotNull));
      snapshots.clear();

      // Exactly the unmark-mastered sequence the word detail screen runs. The
      // mastered_words delete fires a watched-table event, so the day stream
      // reloads while this sequence is still running.
      final mastered = MasteredWordStore(db);
      await mastered.unmarkMastered(meeting.key);
      await study.rebuildTodayQueueForPlan(plan: plan, now: clock.nowUtc());
      await pumpEventQueue();

      expect(
        snapshots,
        everyElement(isNotNull),
        reason:
            'the signature drop and rebalance share one transaction, so no '
            'reload observes an unprepared day',
      );
      final rebuilt = await study.loadPreparedDay(
        plan: plan,
        localDate: day.localDate,
      );
      expect(rebuilt, isNotNull);
      expect(rebuilt!.items.map((item) => item.wordKey), contains(meeting.key));
      expect(
        rebuilt.items.where(
          (item) => item.item.itemType == DailyItemType.newItem,
        ),
        hasLength(2),
        reason: 'quota-aware rebuild keeps both words',
      );
    },
  );
  test('removePendingItemsForWord keeps started and rated items', () async {
    final seeded = await seedNewWord();
    final plan = seeded.plan;
    final word = seeded.word;
    // rate() marks the daily item as rated, which protects it from pruning.
    await study.rate(
      plan: plan,
      canonicalWordKey: word.key,
      rating: LearningRating.good,
      reviewedAt: _t0,
      localDate: _t0.toIso8601String().substring(0, 10),
    );

    await study.removePendingItemsForWord(word.key);

    final today = await study.loadOrCreateDay(plan: plan, clock: clock);
    expect(today.items.map((item) => item.wordKey), contains(word.key));
  });

  test(
    'a plan draws one random deck once and consumes it across days',
    () async {
      final heads = ['alpha', 'beta', 'gamma', 'delta', 'epsilon'];
      await importPack(
        _pack('source.deck-order', [
          for (final head in heads) _word(id: head, headword: head),
        ]),
      );
      final plan = await savePlan(dailyNewCount: 2);
      String deckKey(String head) => _key(head);
      final deckOrder = heads.map(deckKey).toList()
        ..sort(
          (left, right) => planDeckRank(
            plan.id,
            left,
          ).compareTo(planDeckRank(plan.id, right)),
        );

      // Day one takes the head of the deck.
      final first = await study.loadOrCreateDay(plan: plan, clock: clock);
      expect(first.newItems.map((item) => item.wordKey).toList(), [
        deckOrder[0],
        deckOrder[1],
      ]);

      // Finish both day-one words.
      for (final view in first.newItems) {
        await completeWord(
          plan,
          view.word,
          localDate: first.localDate,
          startedAt: _t0.add(const Duration(minutes: 5)),
        );
      }

      // Day two continues the same deck instead of drawing again.
      final laterClock = FixedLearningClock(_t0.add(const Duration(days: 1)));
      final nextStudy = StudyRepository(
        db,
        clock: laterClock,
        library: library,
      );
      final second = await nextStudy.loadOrCreateDay(
        plan: plan,
        clock: laterClock,
      );
      expect(second.newItems.map((item) => item.wordKey).toList(), [
        deckOrder[2],
        deckOrder[3],
      ]);
    },
  );
}
