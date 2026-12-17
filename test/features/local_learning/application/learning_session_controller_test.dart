import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_mappers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/daily_learning_scheduler.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/english_meaning_choice.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);

LearningQuestion _choice(String id, {required String stem, String? formKey}) {
  return LearningQuestion(
    id: id,
    type: LearningQuestionType.choice,
    stem: stem,
    options: const ['学习', '旅行'],
    answers: const ['学习'],
    explanation: 'Study means 学习.',
    formKey: formKey,
  );
}

LearningQuestion _fill(String id, {required String stem, String? formKey}) {
  return LearningQuestion(
    id: id,
    type: LearningQuestionType.fillBlank,
    stem: stem,
    answers: const ['study'],
    formKey: formKey,
  );
}

LearningQuestion _dictation(
  String id, {
  required String answer,
  String? formKey,
}) {
  return LearningQuestion(
    id: id,
    type: LearningQuestionType.dictation,
    stem: '听写',
    answers: [answer],
    formKey: formKey,
  );
}

/// One choice, one dictation and one fill-blank question per word, so every
/// scheduler slot has real content.
List<LearningQuestion> _questions(String id, String headword) {
  return [
    _choice('$id.general', stem: 'Choose $headword.'),
    _dictation('$id.dictation', answer: headword, formKey: 'base'),
    _fill('$id.base.fill', stem: 'I ___ $headword.', formKey: 'base'),
  ];
}

LearningWord _word({
  required String id,
  required String headword,
  List<String> definitions = const ['释义'],
  List<LearningQuestion>? questions,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: 'definition',
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: definitions,
    questions: questions ?? _questions(id, headword),
  );
}

LearningPack _pack({required String id, required List<LearningWord> words}) {
  return LearningPack(
    id: id,
    version: 1,
    title: id,
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: words,
  );
}

LearningPack _oneWordPack({List<LearningQuestion>? questions}) {
  return _pack(
    id: 'test.pack',
    words: [_word(id: 'test.word', headword: 'study', questions: questions)],
  );
}

LearningPack _oneWordPackWithoutDictation() {
  return _oneWordPack(
    questions: [
      _choice('test.word.general', stem: 'Choose study.'),
      _choice(
        'test.word.base.choice',
        stem: 'Choose the base form.',
        formKey: 'base',
      ),
      _fill('test.word.base.fill', stem: 'I ___ English.', formKey: 'base'),
    ],
  );
}

LearningPack _multiWordPack({required int count}) {
  final headwords = [
    'meeting',
    'travel',
    'greeting',
    'budget',
    'contract',
  ].take(count).toList();
  return _pack(
    id: 'test.pack.multi',
    words: [
      for (var index = 0; index < headwords.length; index++)
        _word(id: headwords[index], headword: headwords[index]),
    ],
  );
}

Future<ProviderContainer> _containerWithDay({
  AppDatabase? database,
  StudyRepository? studyRepository,
  LearningClock? clock,
  List<LearningPack>? packs,
  DailyLearningScheduler? scheduler,
  int dailyNewCount = 10,
  List<String>? selectedMaterialIds,
}) async {
  final db = database ?? AppDatabase.forTesting(NativeDatabase.memory());
  if (database == null) {
    addTearDown(db.close);
  }
  final effectiveClock = clock ?? FixedLearningClock(_now);
  final library = LearningLibraryRepository(db, clock: effectiveClock);
  final materialIds = <String>[];
  for (final pack in packs ?? [_oneWordPack()]) {
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [pack]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
    materialIds.add(pack.id);
  }
  await library.savePlan(
    materialIds: selectedMaterialIds ?? materialIds,
    languageCode: 'en',
    dailyNewCount: dailyNewCount,
  );

  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      learningClockProvider.overrideWithValue(effectiveClock),
      if (studyRepository != null)
        studyRepositoryProvider.overrideWithValue(studyRepository),
      learningSessionProvider.overrideWith((ref) {
        return LearningSessionController(
          library: ref.watch(libraryRepositoryProvider),
          study: ref.watch(studyRepositoryProvider),
          mastered: ref.watch(masteredWordStoreProvider),
          clock: ref.watch(learningClockProvider),
          scheduler: scheduler,
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

int _correctOptionIndex(LearningQuestion question) {
  return question.options.indexOf(question.answers.first);
}

Future<void> _answerCorrect(ProviderContainer container) async {
  final controller = container.read(learningSessionProvider.notifier);
  final question = container.read(learningSessionProvider).currentQuestion!;
  if (question.type == LearningQuestionType.choice) {
    await controller.answer(optionIndex: _correctOptionIndex(question));
  } else {
    await controller.answer(text: question.answers.first);
  }
}

Future<void> _answerWrong(ProviderContainer container) async {
  final controller = container.read(learningSessionProvider.notifier);
  final question = container.read(learningSessionProvider).currentQuestion!;
  if (question.type == LearningQuestionType.choice) {
    await controller.answer(
      optionIndex:
          (_correctOptionIndex(question) + 1) % question.options.length,
    );
  } else {
    await controller.answer(text: 'definitely-wrong');
  }
}

String _entryLabel(LearningSessionState state) {
  return [
    state.currentItem!.wordKey,
    state.currentReviewSlot!.wire,
    state.currentQuestion!.id,
  ].join('|');
}

/// Drives the whole learning phase with only correct answers until the
/// session transitions, finishes, or fails.
Future<void> _completeLearningPhase(
  ProviderContainer container, {
  void Function(LearningQuestion)? onQuestion,
}) async {
  final controller = container.read(learningSessionProvider.notifier);
  for (var step = 0; step < 60; step++) {
    final state = container.read(learningSessionProvider);
    switch (state.phase) {
      case LearningSessionPhase.showingWord:
        await controller.remember();
      case LearningSessionPhase.answering when state.wrongAnswer:
        await controller.continueAfterWrong();
      case LearningSessionPhase.answering:
        onQuestion?.call(state.currentQuestion!);
        await _answerCorrect(container);
      case LearningSessionPhase.transitioning:
      case LearningSessionPhase.finished:
        return;
      default:
        fail('Unexpected phase ${state.phase} during learning.');
    }
  }
  fail('The learning phase did not settle.');
}

/// Marks every given canonical word due twelve hours after the fixture time so
/// a later local day picks it up as reinforcement work.
Future<void> _makeWordsDue(AppDatabase db, Iterable<String> wordKeys) async {
  await (db.update(
    db.learningCards,
  )..where((row) => row.canonicalWordKey.isIn(wordKeys.toList()))).write(
    LearningCardsCompanion(dueDate: Value(_now.add(const Duration(hours: 12)))),
  );
}

final class _MutableLearningClock extends LearningClock {
  _MutableLearningClock(this._now);

  DateTime _now;

  @override
  Duration get localOffset => Duration.zero;

  @override
  DateTime nowUtc() => _now;

  void advance(Duration duration) {
    _now = _now.add(duration);
  }
}

final class _DelayedBeginRepository extends StudyRepository {
  _DelayedBeginRepository(super.database, {super.clock, super.library});

  int beginCalls = 0;
  final Completer<void> beginGate = Completer<void>();
  final Completer<void> beginStarted = Completer<void>();

  @override
  Future<DailyItem> beginLearningWord({
    required String planId,
    required String localDate,
    required String canonicalWordKey,
    required DateTime changedAt,
  }) async {
    beginCalls++;
    if (!beginStarted.isCompleted) {
      beginStarted.complete();
    }
    await beginGate.future;
    return super.beginLearningWord(
      planId: planId,
      localDate: localDate,
      canonicalWordKey: canonicalWordKey,
      changedAt: changedAt,
    );
  }
}

final class _DelayedLearningAnswerRepository extends StudyRepository {
  _DelayedLearningAnswerRepository(
    super.database, {
    super.clock,
    super.library,
  });

  int submitCalls = 0;
  final Completer<void> answerGate = Completer<void>();
  final Completer<void> submitStarted = Completer<void>();

  /// Arms the gate for the next learning answer write only.
  bool armed = false;

  @override
  Future<AnswerWriteResult> submitLearningAnswer({
    required LearningPlan plan,
    required String canonicalWordKey,
    required String canonicalQuestionKey,
    LearningQuestion? presentedQuestion,
    required String localDate,
    String? answerText,
    int? optionIndex,
    required DateTime answeredAt,
  }) async {
    submitCalls++;
    if (!submitStarted.isCompleted) {
      submitStarted.complete();
    }
    if (armed) {
      armed = false;
      await answerGate.future;
    }
    return super.submitLearningAnswer(
      plan: plan,
      canonicalWordKey: canonicalWordKey,
      canonicalQuestionKey: canonicalQuestionKey,
      presentedQuestion: presentedQuestion,
      localDate: localDate,
      answerText: answerText,
      optionIndex: optionIndex,
      answeredAt: answeredAt,
    );
  }
}

final class _PreferredWordScheduler extends DailyLearningScheduler {
  _PreferredWordScheduler() : super(random: Random(17));

  String? preferredWordKey;

  @override
  List<T> shuffled<T>(List<T> values) {
    final ordered = super.shuffled(values);
    final preferred = preferredWordKey;
    if (preferred == null) {
      return ordered;
    }
    final index = ordered.indexWhere((value) {
      if (value is DailyStudyItemView) {
        return value.wordKey == preferred;
      }
      return value is String && value == preferred;
    });
    if (index <= 0) {
      return ordered;
    }
    final picked = ordered.removeAt(index);
    ordered.insert(0, picked);
    return ordered;
  }
}

void main() {
  test('masterCurrentWord marks the word and advances the session', () async {
    final container = await _containerWithDay(
      packs: [_multiWordPack(count: 2)],
      dailyNewCount: 2,
    );
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);
    final mastered = container.read(masteredWordStoreProvider);

    await controller.start();
    var state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.showingWord);
    final masteredKey = state.currentItem!.wordKey;

    await controller.masterCurrentWord();

    expect(await mastered.isMastered(masteredKey), isTrue);
    final rows = await (db.select(
      db.dailyItems,
    )..where((row) => row.canonicalWordKey.equals(masteredKey))).get();
    expect(
      rows.where((row) => row.status == DailyItemStatus.pending.wire),
      isEmpty,
    );
    state = container.read(learningSessionProvider);
    expect(state.currentItem?.wordKey, isNot(masteredKey));
    expect(state.hasError, isFalse);
  });

  test('masterCurrentWord is a no-op outside the word-card phase', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);

    await controller.start();
    await controller.remember();
    final before = container.read(learningSessionProvider);
    expect(before.phase, LearningSessionPhase.answering);

    await controller.masterCurrentWord();

    expect(container.read(learningSessionProvider), same(before));
  });
  test('remember moves a new word to an immediate dictation', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);

    await controller.start();
    var state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.showingWord);
    expect(state.stage, LearningSessionStage.learning);
    expect(state.plan, isNotNull);
    expect(state.word!.headword, 'study');
    expect(state.currentQuestion, isNull);
    expect(state.phaseTotalCount, 1);
    expect(state.phaseCompletedCount, 0);

    await controller.remember();
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.answering);
    expect(state.currentQuestion!.type, LearningQuestionType.dictation);
    expect(state.learningCorrectCount, 0);
  });

  test('dictation success does not advance ordinary answer count', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);

    await controller.start();
    await controller.remember();
    await _answerCorrect(container);

    final state = container.read(learningSessionProvider);
    expect(state.learningCorrectCount, 0);
    expect(state.learningDictationPassed, isTrue);
    expect(state.currentItem!.item.status, DailyItemStatus.pending);
  });

  test('resume preserves ordinary and dictation progress together', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);

    await controller.start();
    await controller.remember();
    await _answerCorrect(container);
    await _answerCorrect(container);
    await _answerCorrect(container);

    var state = container.read(learningSessionProvider);
    expect(state.learningCorrectCount, 2);
    expect(state.learningDictationPassed, isTrue);

    await controller.start();

    state = container.read(learningSessionProvider);
    expect(state.learningCorrectCount, 2);
    expect(state.learningDictationPassed, isTrue);
    expect(state.currentItem!.item.status, DailyItemStatus.pending);
  });

  test(
    'three ordinary correct answers force dictation before completion',
    () async {
      final container = await _containerWithDay(
        packs: [_oneWordPackWithoutDictation()],
      );
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);

      await controller.start();
      await controller.remember();
      expect(
        container.read(learningSessionProvider).currentQuestion!.type,
        LearningQuestionType.dictation,
      );
      await _answerWrong(container);
      await controller.continueAfterWrong();

      for (var index = 0; index < 3; index++) {
        final before = container.read(learningSessionProvider);
        expect(
          before.currentQuestion!.type,
          isNot(LearningQuestionType.dictation),
        );
        await _answerCorrect(container);
      }

      var state = container.read(learningSessionProvider);
      expect(state.learningCorrectCount, 3);
      expect(state.learningDictationPassed, isFalse);
      expect(state.currentItem!.item.status, DailyItemStatus.pending);
      expect(state.currentQuestion!.type, LearningQuestionType.dictation);

      await _answerCorrect(container);
      state = container.read(learningSessionProvider);
      expect(state.learningCorrectCount, 3);
      expect(state.phase, LearningSessionPhase.finished);
      final persisted = await db.select(db.dailyItems).getSingle();
      expect(persisted.learningDictationPassedAt, isNotNull);
      expect(persisted.status, DailyItemStatus.done.wire);
    },
  );

  test(
    'new word without dictation completes through synthesized dictation',
    () async {
      final container = await _containerWithDay(
        packs: [_oneWordPackWithoutDictation()],
      );
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);

      await controller.start();
      await _completeLearningPhase(container);

      final item = await db.select(db.dailyItems).getSingle();
      expect(item.learningCorrectCount, 3);
      expect(item.learningDictationPassedAt, isNotNull);
      expect(item.status, DailyItemStatus.done.wire);
    },
  );

  test(
    'each newly presented word or question gets a new appearance id',
    () async {
      final container = await _containerWithDay();
      final controller = container.read(learningSessionProvider.notifier);

      await controller.start();
      final first = container
          .read(learningSessionProvider)
          .pronunciationAppearanceId;
      expect(first, isPositive);

      await controller.remember();
      final second = container
          .read(learningSessionProvider)
          .pronunciationAppearanceId;
      expect(second, isNot(first));

      await _answerWrong(container);
      final feedback = container
          .read(learningSessionProvider)
          .pronunciationAppearanceId;
      expect(feedback, second);
    },
  );

  test('requeued review gets a new appearance id when shown again', () async {
    final clock = _MutableLearningClock(_now);
    final container = await _containerWithDay(
      clock: clock,
      packs: [_multiWordPack(count: 2)],
      dailyNewCount: 2,
      scheduler: DailyLearningScheduler(random: Random(11)),
    );
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);

    await controller.start();
    final firstDayKeys = container
        .read(learningSessionProvider)
        .today!
        .items
        .map((view) => view.wordKey)
        .toList();
    await _completeLearningPhase(container);
    await _makeWordsDue(db, firstDayKeys);

    clock.advance(const Duration(days: 1));
    await controller.ensureCurrentContext();

    var state = container.read(learningSessionProvider);
    expect(state.stage, LearningSessionStage.reinforcement);
    expect(state.phase, LearningSessionPhase.answering);
    final firstWordKey = state.currentItem!.wordKey;
    final firstQuestionId = state.currentQuestion!.id;
    final firstAppearance = state.pronunciationAppearanceId;

    await _answerWrong(container);
    expect(
      container.read(learningSessionProvider).pronunciationAppearanceId,
      firstAppearance,
    );
    await controller.continueAfterWrong();

    for (var step = 0; step < 12; step++) {
      state = container.read(learningSessionProvider);
      if (state.phase != LearningSessionPhase.answering) {
        break;
      }
      if (state.currentItem!.wordKey == firstWordKey &&
          state.currentQuestion!.id == firstQuestionId) {
        break;
      }
      if (state.wrongAnswer) {
        await controller.continueAfterWrong();
      } else {
        await _answerCorrect(container);
      }
    }

    state = container.read(learningSessionProvider);
    expect(state.currentItem!.wordKey, firstWordKey);
    expect(state.currentQuestion!.id, firstQuestionId);
    expect(state.pronunciationAppearanceId, isNot(firstAppearance));
  });

  test('one prior-word question appears before the next new card', () async {
    final container = await _containerWithDay(
      packs: [_multiWordPack(count: 3)],
    );
    final controller = container.read(learningSessionProvider.notifier);

    await controller.start();
    var state = container.read(learningSessionProvider);
    final firstWordKey = state.currentItem!.wordKey;
    final firstHeadword = state.word!.headword;

    // Word A: remember and answer its immediate dictation.
    await controller.remember();
    await _answerCorrect(container);

    // Word B card comes next because A only needs its interleave once B has
    // produced a practice question.
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.showingWord);
    final secondWordKey = state.currentItem!.wordKey;
    expect(secondWordKey, isNot(firstWordKey));

    await controller.remember();
    expect(
      container.read(learningSessionProvider).currentQuestion!.type,
      LearningQuestionType.dictation,
    );
    await _answerCorrect(container);

    // B's interleave must pull a question from an earlier word, not B.
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.answering);
    expect(state.currentItem!.wordKey, firstWordKey);
    expect(state.currentItem!.word.headword, firstHeadword);
    expect(
      state.currentQuestion!.type,
      anyOf(LearningQuestionType.dictation, LearningQuestionType.choice),
    );

    await _answerCorrect(container);

    // Only then does the next new card appear.
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.showingWord);
    expect(
      state.currentItem!.wordKey,
      isNot(anyOf(firstWordKey, secondWordKey)),
    );
  });

  test('two consecutive wrong answers for one word reset to relearn', () async {
    final container = await _containerWithDay(
      packs: [_multiWordPack(count: 2)],
    );
    final controller = container.read(learningSessionProvider.notifier);

    await controller.start();
    final firstWordKey = container
        .read(learningSessionProvider)
        .currentItem!
        .wordKey;
    await controller.remember();
    await _answerWrong(container);
    await controller.continueAfterWrong();

    // The wrong initial check requeues the card flow: the next new card
    // comes before repeating the pending initial check.
    var state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.showingWord);
    final secondWordKey = state.currentItem!.wordKey;
    expect(secondWordKey, isNot(firstWordKey));

    await controller.remember();
    await _answerCorrect(container);
    // No earlier practice word exists, so B goes straight to practice and
    // the still-incomplete A initial check comes next.
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.answering);
    expect(state.currentItem!.wordKey, firstWordKey);

    // Second wrong answer for A resets it to the relearn card.
    await _answerWrong(container);
    await controller.continueAfterWrong();

    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.showingWord);
    expect(state.currentItem!.wordKey, firstWordKey);
    expect(state.learningCorrectCount, 0);

    // The relearn card restarts the initial check with reset counters.
    await controller.remember();
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.answering);
    expect(state.currentQuestion!.type, LearningQuestionType.dictation);
    expect(state.learningCorrectCount, 0);
  });

  test('a correct answer in between resets the wrong-streak chain', () async {
    final container = await _containerWithDay(
      packs: [_oneWordPackWithoutDictation()],
    );
    final controller = container.read(learningSessionProvider.notifier);

    await controller.start();
    await controller.remember();
    await _answerWrong(container);
    await controller.continueAfterWrong();
    await _answerCorrect(container);

    var state = container.read(learningSessionProvider);
    expect(state.learningCorrectCount, 1);
    expect(state.phase, LearningSessionPhase.answering);

    await _answerWrong(container);
    await controller.continueAfterWrong();

    // One wrong answer after a correct one must not reset the word.
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.answering);
    expect(state.learningCorrectCount, 1);

    await _answerCorrect(container);
    await _answerCorrect(container);
    await _answerCorrect(container);
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.finished);
    expect(state.phaseCompletedCount, 1);
    expect(state.phaseTotalCount, 1);
  });

  test('new words are excluded from reinforcement', () async {
    final clock = _MutableLearningClock(_now);
    final container = await _containerWithDay(
      clock: clock,
      packs: [_multiWordPack(count: 2)],
      dailyNewCount: 1,
    );
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);

    await controller.start();
    final firstDayWord = container
        .read(learningSessionProvider)
        .today!
        .newItems
        .single
        .wordKey;
    await _completeLearningPhase(container);
    await _makeWordsDue(db, [firstDayWord]);

    clock.advance(const Duration(days: 1));
    await controller.ensureCurrentContext();

    var state = container.read(learningSessionProvider);
    expect(state.stage, LearningSessionStage.learning);
    expect(state.today!.newItems.single.wordKey, isNot(firstDayWord));

    await _completeLearningPhase(container);
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.transitioning);
    expect(state.today!.reviewItems.single.wordKey, firstDayWord);

    await controller.beginReinforcement();
    while (container.read(learningSessionProvider).phase ==
        LearningSessionPhase.answering) {
      state = container.read(learningSessionProvider);
      final wordKey = state.currentItem!.wordKey;
      expect(state.stage, LearningSessionStage.reinforcement);
      expect(state.currentReviewSlot, isNotNull);
      expect(
        state.today!.reviewItems.map((view) => view.wordKey),
        contains(wordKey),
      );
      expect(
        state.today!.newItems.map((view) => view.wordKey),
        isNot(contains(wordKey)),
      );
      await _answerCorrect(container);
    }
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.finished,
    );
  });

  test('review wrong answer moves to the end of the queue', () async {
    final clock = _MutableLearningClock(_now);
    final container = await _containerWithDay(
      clock: clock,
      packs: [_multiWordPack(count: 2)],
      dailyNewCount: 2,
      scheduler: DailyLearningScheduler(random: Random(11)),
    );
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);

    await controller.start();
    final firstDayKeys = container
        .read(learningSessionProvider)
        .today!
        .items
        .map((view) => view.wordKey)
        .toList();
    await _completeLearningPhase(container);
    await _makeWordsDue(db, firstDayKeys);

    clock.advance(const Duration(days: 1));
    await controller.ensureCurrentContext();

    var state = container.read(learningSessionProvider);
    expect(state.stage, LearningSessionStage.reinforcement);
    expect(state.phase, LearningSessionPhase.answering);

    final shown = <String>[];
    final wrongEntry = _entryLabel(state);
    shown.add(wrongEntry);
    await _answerWrong(container);

    state = container.read(learningSessionProvider);
    expect(state.wrongAnswer, isTrue);
    expect(_entryLabel(state), wrongEntry);

    await controller.continueAfterWrong();
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.answering);
    expect(state.currentItem!.wordKey, isNot(wrongEntry.split('|').first));

    while (true) {
      state = container.read(learningSessionProvider);
      if (state.phase == LearningSessionPhase.finished) {
        break;
      }
      expect(state.phase, LearningSessionPhase.answering);
      if (state.wrongAnswer) {
        await controller.continueAfterWrong();
        continue;
      }
      shown.add(_entryLabel(state));
      await _answerCorrect(container);
    }

    // The wrong entry requeued to the end: shown twice, last of all.
    expect(shown.length, 5);
    expect(shown.where((entry) => entry == shown.first), hasLength(2));
    expect(shown.last, shown.first);
    // The next entry after the wrong answer belongs to the other word.
    final wrongWord = shown.first.split('|').first;
    expect(shown[1].split('|').first, isNot(wrongWord));
    for (var index = 1; index < shown.length; index++) {
      expect(
        shown[index].split('|').first,
        isNot(shown[index - 1].split('|').first),
        reason: 'Reinforcement must avoid consecutive same word: $shown',
      );
    }
  });

  test('a day with nothing pending finishes immediately', () async {
    final clock = _MutableLearningClock(_now);
    final container = await _containerWithDay(clock: clock);
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);

    await controller.start();
    final wordKey = container
        .read(learningSessionProvider)
        .today!
        .items
        .single
        .wordKey;
    await _completeLearningPhase(container);
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.finished,
    );
    // Push the next FSRS review beyond tomorrow so the next day is empty.
    await (db.update(
      db.learningCards,
    )..where((row) => row.canonicalWordKey.equals(wordKey))).write(
      LearningCardsCompanion(dueDate: Value(_now.add(const Duration(days: 5)))),
    );

    clock.advance(const Duration(days: 1));
    await controller.ensureCurrentContext();

    final state = container.read(learningSessionProvider);
    expect(state.today!.localDate, '2026-10-23');
    expect(state.phase, LearningSessionPhase.finished);
    expect(
      state.today!.items,
      isEmpty,
      reason:
          '${state.today!.localDate} ${state.today!.items.map((v) => '${v.wordKey}:${v.item.itemType}:${v.item.status}:${v.item.learningStage}').join(',')}',
    );
    expect(state.completedCount, 0);
    expect(state.totalCount, 0);
  });

  test(
    'an invalid persisted review slot is replaced and the valid slot is kept',
    () async {
      final clock = _MutableLearningClock(_now);
      final container = await _containerWithDay(
        clock: clock,
        packs: [_multiWordPack(count: 2)],
        dailyNewCount: 1,
      );
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);
      final library = container.read(libraryRepositoryProvider);
      final study = container.read(studyRepositoryProvider);

      await controller.start();
      final firstDayWord = container
          .read(learningSessionProvider)
          .today!
          .newItems
          .single
          .wordKey;
      await _completeLearningPhase(container);
      await _makeWordsDue(db, [firstDayWord]);

      clock.advance(const Duration(days: 1));
      final plan = (await library.currentPlan())!;
      final nextDay = await study.loadOrCreateDay(plan: plan, clock: clock);
      final review = nextDay.reviewItems.single;
      final staleDictationKey = review.word.questions
          .firstWhere(
            (question) => question.type == LearningQuestionType.dictation,
          )
          .id;
      final otherKey = review.word.questions
          .firstWhere(
            (question) => question.type != LearningQuestionType.dictation,
          )
          .id;
      final otherPassedAt = clock.nowUtc();
      await (db.update(db.dailyItems)..where(
            (row) =>
                row.planId.equals(plan.id) &
                row.localDate.equals(nextDay.localDate) &
                row.canonicalWordKey.equals(review.wordKey),
          ))
          .write(
            DailyItemsCompanion(
              reviewDictationQuestionKey: Value(staleDictationKey),
              reviewOtherQuestionKey: Value(otherKey),
              reviewOtherPassedAt: Value(otherPassedAt),
            ),
          );
      await (db.delete(db.canonicalQuestions)..where(
            (row) =>
                row.canonicalWordKey.equals(review.wordKey) &
                row.key.equals(staleDictationKey),
          ))
          .go();
      final source = review.word.sources.single;
      final sourceRow =
          await (db.select(db.sourceWords)..where(
                (row) =>
                    row.packId.equals(source.packId) &
                    row.id.equals(source.word.id),
              ))
              .getSingle();
      final updatedSource = sourceWordToRow(
        LearningWord(
          id: source.word.id,
          headword: source.word.headword,
          reading: source.word.reading,
          partOfSpeech: source.word.partOfSpeech,
          senseKey: source.word.senseKey,
          definitions: source.word.definitions,
          examples: source.word.examples,
          forms: source.word.forms,
          questions: [
            for (final question in source.word.questions)
              if (canonicalQuestionKey(question) != staleDictationKey) question,
          ],
        ),
        packId: source.packId,
        sortIndex: sourceRow.sortIndex,
      );
      await (db.update(db.sourceWords)..where(
            (row) =>
                row.packId.equals(source.packId) &
                row.id.equals(source.word.id),
          ))
          .write(
            SourceWordsCompanion(
              questionsJson: Value(updatedSource.questionsJson),
            ),
          );

      await controller.start();
      await _completeLearningPhase(container);
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.transitioning,
      );
      await controller.beginReinforcement();

      final state = container.read(learningSessionProvider);
      expect(state.stage, LearningSessionStage.reinforcement);
      final item = state.today!.reviewItems.single.item;
      expect(item.reviewOtherQuestionKey, otherKey);
      expect(item.reviewOtherPassedAt, otherPassedAt);
      final dictationKey = item.reviewDictationQuestionKey;
      expect(dictationKey, isNotNull);
      expect(dictationKey, isNot(staleDictationKey));
      final currentQuestionKeys = state.today!.reviewItems.single.word.questions
          .map((question) => question.id);
      expect(currentQuestionKeys, isNot(contains(staleDictationKey)));
      expect(currentQuestionKeys, contains(dictationKey));
      expect(state.currentReviewSlot, ReviewQuestionSlot.dictation);

      await _answerCorrect(container);
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.finished,
      );
    },
  );

  test(
    'a passed review slot stays immutable when its question disappears',
    () async {
      final clock = _MutableLearningClock(_now);
      final container = await _containerWithDay(
        clock: clock,
        packs: [_multiWordPack(count: 2)],
        dailyNewCount: 1,
      );
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);
      final library = container.read(libraryRepositoryProvider);
      final study = container.read(studyRepositoryProvider);

      await controller.start();
      final firstDayWord = container
          .read(learningSessionProvider)
          .today!
          .newItems
          .single
          .wordKey;
      await _completeLearningPhase(container);
      await _makeWordsDue(db, [firstDayWord]);

      clock.advance(const Duration(days: 1));
      final plan = (await library.currentPlan())!;
      final nextDay = await study.loadOrCreateDay(plan: plan, clock: clock);
      final review = nextDay.reviewItems.single;
      final passedDictationKey = review.word.questions
          .firstWhere(
            (question) => question.type == LearningQuestionType.dictation,
          )
          .id;
      final otherKey = review.word.questions
          .firstWhere(
            (question) => question.type != LearningQuestionType.dictation,
          )
          .id;
      final passedAt = clock.nowUtc();
      await (db.update(db.dailyItems)..where(
            (row) =>
                row.planId.equals(plan.id) &
                row.localDate.equals(nextDay.localDate) &
                row.canonicalWordKey.equals(review.wordKey),
          ))
          .write(
            DailyItemsCompanion(
              reviewDictationQuestionKey: Value(passedDictationKey),
              reviewDictationPassedAt: Value(passedAt),
              reviewOtherQuestionKey: Value(otherKey),
            ),
          );
      await (db.delete(db.canonicalQuestions)..where(
            (row) =>
                row.canonicalWordKey.equals(review.wordKey) &
                row.key.equals(passedDictationKey),
          ))
          .go();

      await controller.start();
      await _completeLearningPhase(container);
      await controller.beginReinforcement();

      final state = container.read(learningSessionProvider);
      final item = state.today!.reviewItems.single.item;
      expect(item.reviewDictationQuestionKey, passedDictationKey);
      expect(item.reviewDictationPassedAt, passedAt);
      expect(item.reviewOtherQuestionKey, otherKey);
      expect(state.currentReviewSlot, ReviewQuestionSlot.other);

      await _answerCorrect(container);
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.finished,
      );
    },
  );

  test(
    'remember ignores a double tap while the first write is pending',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = FixedLearningClock(_now);
      final library = LearningLibraryRepository(db, clock: clock);
      final delayed = _DelayedBeginRepository(
        db,
        clock: clock,
        library: library,
      );
      final container = await _containerWithDay(
        database: db,
        studyRepository: delayed,
      );
      final controller = container.read(learningSessionProvider.notifier);
      await controller.start();

      final first = controller.remember();
      expect(container.read(learningSessionProvider).loading, isTrue);
      final second = controller.remember();
      await delayed.beginStarted.future;
      expect(delayed.beginCalls, 1);

      delayed.beginGate.complete();
      await Future.wait([first, second]);
      expect(delayed.beginCalls, 1);
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.answering,
      );
    },
  );

  test(
    'answer ignores a double tap while the first write is pending',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = FixedLearningClock(_now);
      final library = LearningLibraryRepository(db, clock: clock);
      final delayed = _DelayedLearningAnswerRepository(
        db,
        clock: clock,
        library: library,
      );
      final container = await _containerWithDay(
        database: db,
        studyRepository: delayed,
      );
      final controller = container.read(learningSessionProvider.notifier);
      await controller.start();
      await controller.remember();

      delayed.armed = true;
      final first = controller.answer(text: 'study');
      await delayed.submitStarted.future;
      expect(container.read(learningSessionProvider).loading, isTrue);
      final second = controller.answer(text: 'study');
      expect(delayed.submitCalls, 1);

      delayed.answerGate.complete();
      await Future.wait([first, second]);
      expect(delayed.submitCalls, 1);
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.answering,
      );
    },
  );

  test('wrong answer exposes the reference answer and continue flow', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);
    await controller.start();
    await controller.remember();
    final question = container.read(learningSessionProvider).currentQuestion!;

    await _answerWrong(container);

    final wrong = container.read(learningSessionProvider);
    expect(wrong.phase, LearningSessionPhase.answering);
    expect(wrong.wrongAnswer, isTrue);
    expect(wrong.referenceAnswer, question.answers.first);
    expect(wrong.explanation, question.explanation);

    await controller.continueAfterWrong();
    final continuing = container.read(learningSessionProvider);
    expect(continuing.wrongAnswer, isFalse);
    expect(continuing.phase, LearningSessionPhase.answering);

    // Correct the initial check, then finish the word with practice rounds.
    await _completeLearningPhase(container);
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.finished,
    );
  });

  test('writing an answer does not invoke a library-change callback', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);

    await controller.start();
    await controller.remember();
    await _answerCorrect(container);
    await _answerCorrect(container);

    final state = container.read(learningSessionProvider);
    expect(
      state.phase,
      anyOf(
        LearningSessionPhase.answering,
        LearningSessionPhase.showingWord,
        LearningSessionPhase.finished,
      ),
    );
    expect(await db.select(db.attempts).get(), hasLength(2));
    expect(
      () => (controller as dynamic).flushLibraryChanges(),
      throwsNoSuchMethodError,
      reason: 'the session must not own a deferred library-change channel',
    );
  });
  test(
    'same-day source content changes reload the frozen queue in place',
    () async {
      final container = await _containerWithDay();
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);

      await controller.start();
      final before = container.read(learningSessionProvider);
      final itemKeys = before.today!.items.map((view) => view.wordKey).toList();
      final itemTypes = before.today!.items
          .map((view) => view.item.itemType)
          .toList();
      final question = before.word!.questions.first;
      final originalStem = question.stem;

      final source = before.word!.sources.single;
      final sourceRow =
          await (db.select(db.sourceWords)..where(
                (row) =>
                    row.packId.equals(source.packId) &
                    row.id.equals(source.word.id),
              ))
              .getSingle();
      final updatedSource = sourceWordToRow(
        LearningWord(
          id: source.word.id,
          headword: source.word.headword,
          reading: source.word.reading,
          partOfSpeech: source.word.partOfSpeech,
          senseKey: source.word.senseKey,
          definitions: source.word.definitions,
          examples: source.word.examples,
          forms: source.word.forms,
          questions: [
            for (var index = 0; index < source.word.questions.length; index++)
              if (index == 0)
                LearningQuestion(
                  id: source.word.questions[index].id,
                  wordId: source.word.questions[index].wordId,
                  type: source.word.questions[index].type,
                  stem: 'Updated persisted question.',
                  options: source.word.questions[index].options,
                  answers: source.word.questions[index].answers,
                  explanation: source.word.questions[index].explanation,
                  caseSensitive: source.word.questions[index].caseSensitive,
                  formKey: source.word.questions[index].formKey,
                )
              else
                source.word.questions[index],
          ],
        ),
        packId: source.packId,
        sortIndex: sourceRow.sortIndex,
      );
      await (db.update(db.sourceWords)..where(
            (row) =>
                row.packId.equals(source.packId) &
                row.id.equals(source.word.id),
          ))
          .write(
            SourceWordsCompanion(
              questionsJson: Value(updatedSource.questionsJson),
            ),
          );

      await controller.ensureCurrentContext();

      final after = container.read(learningSessionProvider);
      expect(after.today!.items.map((view) => view.wordKey).toList(), itemKeys);
      expect(
        after.today!.items.map((view) => view.item.itemType).toList(),
        itemTypes,
      );
      expect(
        after.word!.questions.map((value) => value.stem),
        isNot(contains(originalStem)),
      );
      expect(
        after.word!.questions.map((value) => value.stem),
        contains('Updated persisted question.'),
      );
    },
  );

  test('optionWords-only source change reloads the active question', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);
    await controller.start();
    final before = container.read(learningSessionProvider);
    final source = before.word!.sources.single;
    final sourceRow =
        await (db.select(db.sourceWords)..where(
              (row) =>
                  row.packId.equals(source.packId) &
                  row.id.equals(source.word.id),
            ))
            .getSingle();
    final updated = LearningWord(
      id: source.word.id,
      headword: source.word.headword,
      reading: source.word.reading,
      partOfSpeech: source.word.partOfSpeech,
      senseKey: source.word.senseKey,
      definitions: source.word.definitions,
      examples: source.word.examples,
      forms: source.word.forms,
      questions: [
        for (final question in source.word.questions)
          if (question.type == LearningQuestionType.choice)
            LearningQuestion(
              id: question.id,
              wordId: question.wordId,
              type: question.type,
              stem: question.stem,
              options: question.options,
              answers: question.answers,
              optionWords: const ['study', 'travel'],
              explanation: question.explanation,
              caseSensitive: question.caseSensitive,
            )
          else
            question,
      ],
    );
    final updatedRow = sourceWordToRow(
      updated,
      packId: source.packId,
      sortIndex: sourceRow.sortIndex,
    );
    await (db.update(db.sourceWords)..where(
          (row) =>
              row.packId.equals(source.packId) & row.id.equals(source.word.id),
        ))
        .write(
          SourceWordsCompanion(questionsJson: Value(updatedRow.questionsJson)),
        );

    await controller.ensureCurrentContext();

    final afterChoice = container
        .read(learningSessionProvider)
        .word!
        .questions
        .firstWhere((question) => question.type == LearningQuestionType.choice);
    expect(afterChoice.optionWords, ['study', 'travel']);
  });

  test('session resume continues the persisted two-phase state', () async {
    final container = await _containerWithDay(
      packs: [_multiWordPack(count: 2)],
    );
    final controller = container.read(learningSessionProvider.notifier);
    await controller.start();
    final answeredWordKey = container
        .read(learningSessionProvider)
        .currentItem!
        .wordKey;
    await controller.remember();
    await _answerCorrect(container);

    final beforeResume = container.read(learningSessionProvider);
    expect(
      beforeResume.phase,
      anyOf(LearningSessionPhase.showingWord, LearningSessionPhase.answering),
    );
    expect(beforeResume.wrongAnswer, isFalse);
    final resumedWordKey = beforeResume.currentItem!.wordKey;

    await controller.start();

    final resumed = container.read(learningSessionProvider);
    expect(resumed.phase, beforeResume.phase);
    expect(resumed.currentItem!.wordKey, resumedWordKey);
    final answered = resumed.today!.newItems.firstWhere(
      (view) => view.wordKey == answeredWordKey,
    );
    expect(answered.item.learningCorrectCount, 0);
    expect(answered.item.learningDictationPassedAt, isNotNull);
  });

  test('wrong answer keeps the wrong entry until the user continues', () async {
    final container = await _containerWithDay();
    final controller = container.read(learningSessionProvider.notifier);
    await controller.start();
    await controller.remember();

    await _answerWrong(container);

    final wrong = container.read(learningSessionProvider);
    expect(wrong.phase, LearningSessionPhase.answering);
    expect(wrong.wrongAnswer, isTrue);
    expect(wrong.currentQuestion, isNotNull);
  });

  test(
    'daily new-count change restarts an active same-scope session',
    () async {
      final container = await _containerWithDay(
        packs: [_multiWordPack(count: 4)],
        dailyNewCount: 1,
      );
      final controller = container.read(learningSessionProvider.notifier);
      await controller.start();
      expect(
        container.read(learningSessionProvider).today!.newItems,
        hasLength(1),
      );

      final library = container.read(libraryRepositoryProvider);
      await library.savePlan(
        materialIds: const ['test.pack.multi'],
        languageCode: 'en',
        dailyNewCount: 3,
      );
      await controller.ensureCurrentContext();

      final state = container.read(learningSessionProvider);
      expect(state.plan!.dailyNewCount, 3);
      expect(state.today!.newItems, hasLength(3));
      expect(state.phase, isNot(LearningSessionPhase.finished));
    },
  );

  test('selected-material change restarts before writing an attempt', () async {
    final container = await _containerWithDay(
      packs: [
        _pack(
          id: 'pack.a',
          words: [_word(id: 'meeting', headword: 'meeting')],
        ),
        _pack(
          id: 'pack.b',
          words: [_word(id: 'travel', headword: 'travel')],
        ),
      ],
      selectedMaterialIds: const ['pack.a'],
    );
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);
    await controller.start();
    expect(
      container.read(learningSessionProvider).currentItem!.word.headword,
      'meeting',
    );

    final library = container.read(libraryRepositoryProvider);
    await library.savePlan(
      materialIds: const ['pack.b'],
      languageCode: 'en',
      dailyNewCount: 10,
    );
    await controller.remember();

    final state = container.read(learningSessionProvider);
    expect(state.plan!.materialIds, ['pack.b']);
    expect(state.currentItem!.word.headword, 'travel');
    expect(await db.select(db.attempts).get(), isEmpty);
  });

  test(
    'answer revalidates daily-new-count before writing an attempt',
    () async {
      final container = await _containerWithDay(
        packs: [_multiWordPack(count: 3)],
        dailyNewCount: 1,
      );
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);
      await controller.start();
      await controller.remember();

      final library = container.read(libraryRepositoryProvider);
      await library.savePlan(
        materialIds: const ['test.pack.multi'],
        languageCode: 'en',
        dailyNewCount: 2,
      );
      await _answerCorrect(container);

      final state = container.read(learningSessionProvider);
      expect(await db.select(db.attempts).get(), isEmpty);
      expect(state.plan!.dailyNewCount, 2);
    },
  );
  test('remember revalidates daily-new-count before starting a word', () async {
    final container = await _containerWithDay(
      packs: [_multiWordPack(count: 3)],
      dailyNewCount: 1,
    );
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);
    await controller.start();

    final library = container.read(libraryRepositoryProvider);
    await library.savePlan(
      materialIds: const ['test.pack.multi'],
      languageCode: 'en',
      dailyNewCount: 2,
    );
    await controller.remember();

    final state = container.read(learningSessionProvider);
    final rows = await db.select(db.dailyItems).get();
    expect(state.plan!.dailyNewCount, 2);
    expect(
      rows.every((row) => row.learningStage == LearningWordStage.card.wire),
      isTrue,
    );
  });

  test(
    'a wrong interleaved answer still completes the pending afterInitial word',
    () async {
      final container = await _containerWithDay(
        packs: [_multiWordPack(count: 3)],
      );
      final controller = container.read(learningSessionProvider.notifier);

      await controller.start();
      var state = container.read(learningSessionProvider);
      final firstWordKey = state.currentItem!.wordKey;

      await controller.remember();
      await _answerCorrect(container);

      state = container.read(learningSessionProvider);
      final secondWordKey = state.currentItem!.wordKey;
      await controller.remember();
      await _answerCorrect(container);

      state = container.read(learningSessionProvider);
      expect(state.currentItem!.wordKey, firstWordKey);
      await _answerWrong(container);
      await controller.continueAfterWrong();

      state = container.read(learningSessionProvider);
      expect(state.phase, LearningSessionPhase.showingWord);
      expect(
        state.currentItem!.wordKey,
        isNot(anyOf(firstWordKey, secondWordKey)),
      );
      expect(
        state.today!.newItems
            .firstWhere((view) => view.wordKey == secondWordKey)
            .item
            .learningStage,
        LearningWordStage.practice,
      );
    },
  );

  test('no new words starts the reinforcement phase directly', () async {
    final clock = _MutableLearningClock(_now);
    final container = await _containerWithDay(clock: clock);
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);

    await controller.start();
    final wordKey = container
        .read(learningSessionProvider)
        .currentItem!
        .wordKey;
    await _completeLearningPhase(container);
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.finished,
    );
    await _makeWordsDue(db, [wordKey]);

    clock.advance(const Duration(days: 1));
    await controller.ensureCurrentContext();

    var state = container.read(learningSessionProvider);
    expect(state.today!.newItems, isEmpty);
    expect(state.stage, LearningSessionStage.reinforcement);
    expect(state.phase, LearningSessionPhase.answering);
    expect(state.currentReviewSlot, isNotNull);

    while (container.read(learningSessionProvider).phase ==
        LearningSessionPhase.answering) {
      await _answerCorrect(container);
    }
    state = container.read(learningSessionProvider);
    expect(state.phase, LearningSessionPhase.finished);
    expect(
      state.today!.items.every(
        (view) => view.item.status == DailyItemStatus.done,
      ),
      isTrue,
    );
  });

  test(
    'interleaved word is not repeated at the start of the practice round',
    () async {
      final scheduler = _PreferredWordScheduler();
      final container = await _containerWithDay(
        packs: [_multiWordPack(count: 3)],
        scheduler: scheduler,
      );
      final controller = container.read(learningSessionProvider.notifier);

      await controller.start();
      var state = container.read(learningSessionProvider);

      await controller.remember();
      await _answerCorrect(container);
      state = container.read(learningSessionProvider);

      final secondWordKey = state.currentItem!.wordKey;
      scheduler.preferredWordKey = secondWordKey;
      await controller.remember();
      await _answerCorrect(container);
      state = container.read(learningSessionProvider);

      await _answerCorrect(container);
      state = container.read(learningSessionProvider);
      expect(state.phase, LearningSessionPhase.showingWord);

      await controller.remember();
      await _answerCorrect(container);
      state = container.read(learningSessionProvider);
      expect(state.phase, LearningSessionPhase.answering);
      expect(state.currentItem!.wordKey, secondWordKey);

      await _answerCorrect(container);
      state = container.read(learningSessionProvider);
      expect(state.phase, LearningSessionPhase.answering);
      expect(
        state.currentItem!.wordKey,
        isNot(secondWordKey),
        reason: 'The first round-practice word repeated the interleave.',
      );
    },
  );

  test(
    'recreated session preserves practice ordering from persisted attempts',
    () async {
      final scheduler = _PreferredWordScheduler();
      final container = await _containerWithDay(
        packs: [_multiWordPack(count: 3)],
        scheduler: scheduler,
      );
      final controller = container.read(learningSessionProvider.notifier);
      await controller.start();

      var state = container.read(learningSessionProvider);
      for (var step = 0; step < 30; step++) {
        state = container.read(learningSessionProvider);
        if (state.phase == LearningSessionPhase.showingWord) {
          await controller.remember();
          continue;
        }
        expect(state.phase, LearningSessionPhase.answering);
        final pendingNew = state.today!.newItems
            .where((view) => view.item.status == DailyItemStatus.pending)
            .toList();
        final readyForRoundPractice =
            pendingNew.isNotEmpty &&
            pendingNew.every(
              (view) => view.item.learningStage == LearningWordStage.practice,
            );
        if (readyForRoundPractice &&
            state.currentItem!.item.learningStage ==
                LearningWordStage.practice &&
            state.currentItem!.item.learningCorrectCount < 2) {
          break;
        }
        await _answerCorrect(container);
      }

      state = container.read(learningSessionProvider);
      expect(state.phase, LearningSessionPhase.answering);
      expect(state.currentItem!.item.learningStage, LearningWordStage.practice);
      expect(state.currentItem!.item.learningCorrectCount, lessThan(2));
      final answeredWord = state.currentItem!.wordKey;
      await _answerCorrect(container);

      final practiceWordKeys = state.today!.newItems
          .where(
            (view) =>
                view.item.status == DailyItemStatus.pending &&
                view.item.learningStage == LearningWordStage.practice,
          )
          .map((view) => view.wordKey)
          .toList();
      final study = container.read(studyRepositoryProvider);
      expect(
        await study.latestAttemptWordKey(
          planId: state.plan!.id,
          canonicalWordKeys: practiceWordKeys,
        ),
        answeredWord,
      );

      scheduler.preferredWordKey = answeredWord;
      final recreated = LearningSessionController(
        library: container.read(libraryRepositoryProvider),
        study: study,
        mastered: container.read(masteredWordStoreProvider),
        clock: container.read(learningClockProvider),
        scheduler: scheduler,
      );
      addTearDown(recreated.dispose);
      await recreated.start();

      final resumed = recreated.state;
      expect(resumed.phase, LearningSessionPhase.answering);
      expect(
        resumed.currentItem!.wordKey,
        isNot(answeredWord),
        reason: 'Recreated session rebuilt the round with the word just asked.',
      );
    },
  );

  test('round practice avoids consecutive words when several remain', () async {
    final container = await _containerWithDay(
      packs: [_multiWordPack(count: 3)],
      scheduler: DailyLearningScheduler(random: Random(11)),
    );
    final controller = container.read(learningSessionProvider.notifier);
    await controller.start();

    String? previousPracticeWord;
    var previousHadMultipleCandidates = false;
    var practiceQuestions = 0;

    for (var step = 0; step < 80; step++) {
      final state = container.read(learningSessionProvider);
      if (state.phase == LearningSessionPhase.finished) {
        break;
      }
      if (state.phase == LearningSessionPhase.showingWord) {
        await controller.remember();
        continue;
      }
      expect(state.phase, LearningSessionPhase.answering);
      if (state.wrongAnswer) {
        await controller.continueAfterWrong();
        continue;
      }

      final pendingNew = state.today!.newItems
          .where((view) => view.item.status == DailyItemStatus.pending)
          .toList();
      final inRoundPractice =
          pendingNew.isNotEmpty &&
          pendingNew.every(
            (view) => view.item.learningStage == LearningWordStage.practice,
          );
      if (inRoundPractice) {
        final key = state.currentItem!.wordKey;
        if (previousHadMultipleCandidates) {
          expect(
            key,
            isNot(previousPracticeWord),
            reason: 'Practice repeated $key while several words remained.',
          );
        }
        previousPracticeWord = key;
        previousHadMultipleCandidates = pendingNew.length > 1;
        practiceQuestions++;
      }
      await _answerCorrect(container);
    }

    expect(practiceQuestions, greaterThan(2));
  });

  test('ensure current context restarts after the local day changes', () async {
    final clock = _MutableLearningClock(_now);
    final container = await _containerWithDay(clock: clock);
    final controller = container.read(learningSessionProvider.notifier);
    await controller.start();
    final firstDate = container.read(learningSessionProvider).today!.localDate;

    clock.advance(const Duration(days: 1));
    await controller.ensureCurrentContext();

    final state = container.read(learningSessionProvider);
    expect(state.today!.localDate, isNot(firstDate));
    expect(state.today!.localDate, '2026-10-23');
    expect(state.phase, LearningSessionPhase.showingWord);
  });

  test(
    'ensureCurrentContext reloads a dictation-only daily item change',
    () async {
      final container = await _containerWithDay();
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);

      await controller.start();
      final wordKey = container
          .read(learningSessionProvider)
          .currentItem!
          .wordKey;
      final dictationPassedAt = _now.add(const Duration(minutes: 3));
      await (db.update(db.dailyItems)..where(
            (row) =>
                row.planId.equals(
                  container.read(learningSessionProvider).plan!.id,
                ) &
                row.canonicalWordKey.equals(wordKey),
          ))
          .write(
            DailyItemsCompanion(
              learningDictationPassedAt: Value(dictationPassedAt),
            ),
          );

      await controller.ensureCurrentContext();

      final state = container.read(learningSessionProvider);
      expect(
        state.currentItem!.item.learningDictationPassedAt,
        dictationPassedAt,
      );
      expect(state.learningDictationPassed, isTrue);
    },
  );

  test('cross-day command restarts from the new prepared day', () async {
    final clock = _MutableLearningClock(_now);
    final container = await _containerWithDay(clock: clock);
    final controller = container.read(learningSessionProvider.notifier);
    final db = container.read(appDatabaseProvider);

    await controller.start();
    await controller.remember();
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.answering,
    );

    clock.advance(const Duration(days: 1));
    await _answerCorrect(container);

    final state = container.read(learningSessionProvider);
    expect(state.today!.localDate, '2026-10-23');
    expect(state.phase, LearningSessionPhase.showingWord);
    expect(await db.select(db.attempts).get(), isEmpty);
  });

  test(
    'ensureCurrentContext starts after a material-less plan is reselected',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = FixedLearningClock(_now);
      final library = LearningLibraryRepository(db, clock: clock);
      final preview = await library.previewContentImport(
        LearningContentFile(packs: [_oneWordPack()]),
      );
      await library.applyContentImport(ContentImportPlan.fromPreview(preview));
      await _seedMateriallessPlan(db);

      final controller = LearningSessionController(
        library: library,
        study: StudyRepository(db, clock: clock, library: library),
        mastered: MasteredWordStore(db),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.ensureCurrentContext();
      expect(controller.state.phase, LearningSessionPhase.needsMaterials);

      await library.savePlan(
        materialIds: const ['test.pack'],
        languageCode: 'en',
        dailyNewCount: 10,
      );
      await controller.ensureCurrentContext();

      expect(controller.state.plan!.materialIds, ['test.pack']);
      expect(
        controller.state.phase,
        isNot(LearningSessionPhase.needsMaterials),
      );
      expect(controller.state.today!.newItems, isNotEmpty);
    },
  );

  test('start with a material-less plan never creates a queue', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedLearningClock(_now);
    final library = LearningLibraryRepository(db, clock: clock);
    await _seedMateriallessPlan(db);
    // A historical due card would be queueable if the session prepared a day.
    await _seedDueCard(db, planId: 'plan.materialless');

    final controller = LearningSessionController(
      library: library,
      study: StudyRepository(db, clock: clock, library: library),
      mastered: MasteredWordStore(db),
      clock: clock,
    );
    addTearDown(controller.dispose);

    await controller.start();

    expect(controller.state.phase, LearningSessionPhase.needsMaterials);
    expect(controller.state.today, isNull);
    expect(await db.select(db.dailyItems).get(), isEmpty);
  });

  test(
    'ensureCurrentContext with a material-less plan never reconciles',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = FixedLearningClock(_now);
      final library = LearningLibraryRepository(db, clock: clock);
      await _seedMateriallessPlan(db);
      await _seedDueCard(db, planId: 'plan.materialless');

      final controller = LearningSessionController(
        library: library,
        study: StudyRepository(db, clock: clock, library: library),
        mastered: MasteredWordStore(db),
        clock: clock,
      );
      addTearDown(controller.dispose);

      await controller.ensureCurrentContext();

      expect(controller.state.phase, LearningSessionPhase.needsMaterials);
      expect(await db.select(db.dailyItems).get(), isEmpty);
      expect(
        await (db.select(db.syncState)..where(
              (row) => row.key.like('local_learning.daily_queue_generated.%'),
            ))
            .get(),
        isEmpty,
      );
    },
  );

  test(
    'Chinese-to-English questions run in learning and resume in review',
    () async {
      final clock = _MutableLearningClock(_now);
      final pack = _pack(
        id: 'test.pack.generated',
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
      final container = await _containerWithDay(
        clock: clock,
        packs: [pack],
        dailyNewCount: 2,
        scheduler: DailyLearningScheduler(random: Random(11)),
      );
      final controller = container.read(learningSessionProvider.notifier);
      final db = container.read(appDatabaseProvider);

      await controller.start();
      final first = container.read(learningSessionProvider);
      expect(first.phase, LearningSessionPhase.showingWord);
      expect(first.word!.questions, hasLength(3));
      final choice = first.word!.questions.firstWhere(
        (question) => question.type == LearningQuestionType.choice,
      );
      expect(choice.optionWords, hasLength(2));
      expect(choice.optionWords.first, first.word!.headword);

      final learnedByMeaning = <String>{};
      await _completeLearningPhase(
        container,
        onQuestion: (question) {
          if (question is EnglishMeaningChoice) {
            learnedByMeaning.add(question.answers.single);
          }
        },
      );
      expect(learnedByMeaning, {'alpha', 'beta'});
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.finished,
      );

      final learnedKeys = first.today!.items
          .map((view) => view.wordKey)
          .toList();
      await _makeWordsDue(db, learnedKeys);
      clock.advance(const Duration(days: 1));
      await controller.ensureCurrentContext();

      var state = container.read(learningSessionProvider);
      expect(state.stage, LearningSessionStage.reinforcement);
      expect(state.phase, LearningSessionPhase.answering);
      var reviewed = 0;
      final reviewedByMeaning = <String>{};
      var resumedReview = false;
      while (state.phase != LearningSessionPhase.finished) {
        expect(state.phase, LearningSessionPhase.answering);
        if (state.wrongAnswer) {
          await controller.continueAfterWrong();
          state = container.read(learningSessionProvider);
          continue;
        }
        final question = state.currentQuestion!;
        if (question is EnglishMeaningChoice) {
          expect(question.options, unorderedEquals(['alpha', 'beta']));
          expect(question.stem, question.answers.single == 'alpha' ? '甲' : '乙');
          reviewedByMeaning.add(question.answers.single);
          if (!resumedReview) {
            final wrongIndex = question.options.indexWhere(
              (option) => option != question.answers.single,
            );
            await controller.answer(optionIndex: wrongIndex);
            final feedback = container
                .read(learningSessionProvider)
                .lastAnswer!;
            expect(feedback.correct, isFalse);
            expect(
              feedback.wrongOptionDefinition,
              question.options[wrongIndex] == 'alpha' ? '甲' : '乙',
            );
            await controller.start();
            final resumed = container.read(learningSessionProvider).today!;
            final savedItem = resumed.reviewItems.singleWhere(
              (view) => view.wordKey == question.wordId,
            );
            expect(savedItem.item.reviewOtherQuestionKey, question.id);
            resumedReview = true;
            state = container.read(learningSessionProvider);
            continue;
          }
        }
        await _answerCorrect(container);
        reviewed++;
        state = container.read(learningSessionProvider);
      }
      expect(reviewed, 4);
      expect(reviewedByMeaning, {'alpha', 'beta'});
    },
  );
}

Future<void> _seedMateriallessPlan(AppDatabase db) async {
  await db
      .into(db.learningPlans)
      .insert(
        LearningPlansCompanion.insert(
          id: 'plan.materialless',
          languageCode: 'en',
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}

Future<void> _seedDueCard(AppDatabase db, {required String planId}) async {
  await db
      .into(db.learningCards)
      .insert(
        LearningCardsCompanion.insert(
          cardId: Value(1),
          cardKey: 'card.$planId.study',
          planId: planId,
          canonicalWordKey: 'en|study|learning',
          stability: 1,
          difficulty: 4,
          dueDate: _now.subtract(const Duration(days: 1)),
          createdAt: _now,
          updatedAt: _now,
        ),
      );
}
