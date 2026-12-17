import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/mastered_word_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/english_meaning_choice.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_session_screen.dart';

import '../../../support/harness.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);
const _planId = 'plan.study';
const _packId = 'pack.study';

LearningQuestion _choiceQuestion({int number = 1}) {
  return LearningQuestion(
    id: 'question.$number',
    wordId: 'word.study',
    type: LearningQuestionType.choice,
    stem: number == 1 ? '选择 study 的意思。' : '选择第二个答案。',
    options: const ['学习', '旅行', '唱歌', '吃饭'],
    answers: const ['学习'],
    explanation: 'study 的意思是学习。',
  );
}

LearningWord _word({
  List<LearningQuestion>? questions,
  List<LearningExample> examples = const [],
  List<LearningForm> forms = const [LearningForm(key: 'base', text: 'study')],
}) {
  return LearningWord(
    id: 'word.study',
    headword: 'study',
    senseKey: 'learning',
    forms: forms,
    reading: '/ˈstʌdi/',
    partOfSpeech: 'verb',
    definitions: const ['学习', '研究'],
    examples: examples,
    questions: questions ?? [_choiceQuestion()],
  );
}

CanonicalWord _canonicalWord({
  List<LearningQuestion>? questions,
  List<LearningExample> examples = const [],
  List<LearningForm> forms = const [LearningForm(key: 'base', text: 'study')],
}) {
  return buildCanonicalWords([
    SourceWord(
      packId: _packId,
      languageCode: 'en',
      word: _word(questions: questions, examples: examples, forms: forms),
    ),
  ]).single;
}

LearningCard _card({LearningCardState state = LearningCardState.learning}) {
  final word = _canonicalWord();
  return LearningCard(
    cardId: 1,
    cardKey: cardKeyFor(_planId, word.key),
    planId: _planId,
    wordId: word.key,
    stability: 1,
    difficulty: 4,
    due: _now.add(const Duration(days: 1)),
    lastReview: _now,
    elapsedDays: 0,
    scheduledDays: 1,
    reps: 1,
    lapses: 0,
    state: state,
    createdAt: _now,
    updatedAt: _now,
  );
}

LearningSessionState _sessionState({
  required LearningSessionPhase phase,
  LearningQuestion? question,
  AnswerWriteResult? lastAnswer,
  LearningSessionStage sessionStage = LearningSessionStage.learning,
  LearningWordStage learningStage = LearningWordStage.card,
  DailyItemType itemType = DailyItemType.newItem,
  ReviewQuestionSlot? reviewSlot,
  int learningCorrectCount = 0,
  DateTime? learningDictationPassedAt,
  int phaseCompletedCount = 0,
  int phaseTotalCount = 1,
  LearningCardState cardState = LearningCardState.learning,
  List<LearningExample> examples = const [],
  List<LearningForm> forms = const [LearningForm(key: 'base', text: 'study')],
  int appearanceId = 0,
}) {
  final plan = LearningPlan(
    id: _planId,
    languageCode: 'en',
    dailyNewCount: 10,
    createdAt: _now,
    updatedAt: _now,
  );
  final word = _canonicalWord(
    questions: question == null ? null : [question],
    examples: examples,
    forms: forms,
  );
  final card = _card(state: cardState);
  final item = DailyItem(
    planId: plan.id,
    localDate: '2026-10-22',
    wordId: word.key,
    itemType: itemType,
    status: DailyItemStatus.pending,
    learningStage: learningStage,
    learningCorrectCount: learningCorrectCount,
    learningDictationPassedAt: learningDictationPassedAt,
    reviewDictationQuestionKey: itemType == DailyItemType.review
        ? question?.id
        : null,
    createdAt: _now,
  );
  final view = DailyStudyItemView(item: item, word: word, card: card);
  final items = [view];
  return LearningSessionState(
    phase: phase,
    stage: sessionStage,
    plan: plan,
    today: StudyDay(
      planId: plan.id,
      localDate: '2026-10-22',
      newItems: itemType == DailyItemType.newItem ? items : const [],
      reviewItems: itemType == DailyItemType.review ? items : const [],
    ),
    currentItem: view,
    word: word,
    card: card,
    question: question,
    itemIndex: 0,
    itemCount: 1,
    completedCount: 0,
    totalCount: 1,
    phaseCompletedCount: phaseCompletedCount,
    phaseTotalCount: phaseTotalCount,
    learningCorrectCount: learningCorrectCount,
    currentReviewSlot: itemType == DailyItemType.review ? reviewSlot : null,
    lastAnswer: lastAnswer,
    pronunciationAppearanceId: appearanceId,
  );
}

AnswerWriteResult _wrongAnswer({
  String attemptId = 'attempt.wrong',
  DailyItemType itemType = DailyItemType.newItem,
  int? selectedOptionIndex,
  String? wrongOptionDefinition,
}) {
  return AnswerWriteResult(
    attemptId: attemptId,
    correct: false,
    userAnswer: '旅行',
    referenceAnswer: '学习',
    questionPassed: false,
    selectedOptionIndex: selectedOptionIndex,
    wrongOptionDefinition: wrongOptionDefinition,
    item: DailyItem(
      planId: _planId,
      localDate: '2026-10-22',
      wordId: _canonicalWord().key,
      itemType: itemType,
      status: DailyItemStatus.pending,
      createdAt: _now,
    ),
  );
}

AnswerWriteResult _correctAnswer({String attemptId = 'attempt.correct'}) {
  return AnswerWriteResult(
    attemptId: attemptId,
    correct: true,
    userAnswer: '学习',
    referenceAnswer: '学习',
    questionPassed: true,
    item: DailyItem(
      planId: _planId,
      localDate: '2026-10-22',
      wordId: _canonicalWord().key,
      itemType: DailyItemType.newItem,
      status: DailyItemStatus.pending,
      createdAt: _now,
    ),
  );
}

final class _HarnessSessionController extends LearningSessionController {
  _HarnessSessionController(
    AppDatabase database, {
    required LearningSessionState initial,
    this._afterMaster,
    this._afterRemember,
    this._afterContinue,
    this._afterReinforcement,
    this._afterAnswer,
    this._afterStart,
    this._afterEnsure,
  }) : super(
         library: LearningLibraryRepository(database),
         study: StudyRepository(database),
         clock: const SystemLearningClock(),
         mastered: MasteredWordStore(database),
       ) {
    state = initial;
  }

  final LearningSessionState? _afterMaster;
  final LearningSessionState? _afterRemember;
  final LearningSessionState? _afterContinue;
  final LearningSessionState? _afterReinforcement;
  final LearningSessionState? _afterAnswer;
  final LearningSessionState? _afterStart;
  final LearningSessionState? _afterEnsure;

  int startCalls = 0;
  int masterCalls = 0;
  int ensureCalls = 0;
  int rememberCalls = 0;
  int continueCalls = 0;
  int reinforcementCalls = 0;
  int answerCalls = 0;
  int? answeredOption;
  String? answeredText;

  void show(LearningSessionState next) {
    state = next;
  }

  @override
  Future<void> start() async {
    startCalls++;
    if (_afterStart != null) {
      state = _afterStart;
    }
  }

  @override
  Future<void> ensureCurrentContext() async {
    ensureCalls++;
    if (_afterEnsure != null) {
      state = _afterEnsure;
      return;
    }
    if (state.idle || state.phase == LearningSessionPhase.finished) {
      await start();
    }
  }

  @override
  Future<void> masterCurrentWord() async {
    masterCalls++;
    if (_afterMaster != null) {
      state = _afterMaster;
    }
  }

  @override
  Future<void> remember() async {
    rememberCalls++;
    if (_afterRemember != null) {
      state = _afterRemember;
    }
  }

  @override
  Future<void> continueAfterWrong() async {
    continueCalls++;
    state =
        _afterContinue ??
        state.copyWith(
          phase: LearningSessionPhase.answering,
          clearLastAnswer: true,
          error: null,
        );
  }

  @override
  Future<void> beginReinforcement() async {
    reinforcementCalls++;
    if (_afterReinforcement != null) {
      state = _afterReinforcement;
    }
  }

  @override
  Future<void> answer({String? text, int? optionIndex}) async {
    answerCalls++;
    answeredText = text;
    answeredOption = optionIndex;
    if (_afterAnswer != null) {
      state = _afterAnswer;
    }
  }
}

Widget _screenWithSession(
  LearningSessionState initial, {
  LearningSessionState? afterMaster,
  LearningSessionState? afterRemember,
  LearningSessionState? afterContinue,
  LearningSessionState? afterReinforcement,
  LearningSessionState? afterAnswer,
  LearningSessionState? afterStart,
  LearningSessionState? afterEnsure,
  VoidCallback? onFinished,
  void Function(_HarnessSessionController controller)? onController,
  WordPronouncer? pronouncer,
}) {
  final database = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(database.close);
  final controller = _HarnessSessionController(
    database,
    initial: initial,
    afterMaster: afterMaster,
    afterRemember: afterRemember,
    afterContinue: afterContinue,
    afterReinforcement: afterReinforcement,
    afterAnswer: afterAnswer,
    afterStart: afterStart,
    afterEnsure: afterEnsure,
  );
  onController?.call(controller);
  return ProviderScope(
    overrides: [
      learningSessionProvider.overrideWith((ref) => controller),
      wordPronouncerProvider.overrideWithValue(
        pronouncer ?? _RecordingPronouncer(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: LearningSessionScreen(onFinished: onFinished),
    ),
  );
}

Widget _realSessionScreen(AppDatabase db, LearningClock clock) {
  return ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      learningClockProvider.overrideWithValue(clock),
      wordPronouncerProvider.overrideWithValue(_RecordingPronouncer()),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: const LearningSessionScreen(),
    ),
  );
}

void main() {
  testWidgets('session deep link with a material-less plan shows the prompt', (
    tester,
  ) async {
    useTallSurface(tester);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedLearningClock(_now);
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

    await tester.pumpWidget(_realSessionScreen(db, clock));
    await tester.pumpAndSettle();

    expect(find.text('当前计划需要重新选择资源素材'), findsOneWidget);
    expect(find.byKey(const Key('session-needs-materials')), findsOneWidget);
    expect(await db.select(db.dailyItems).get(), isEmpty);
  });

  testWidgets(
    'study screen shows four choice options and no network error UI',
    (tester) async {
      useTallSurface(tester);
      final question = _choiceQuestion();
      await tester.pumpWidget(
        _screenWithSession(
          _sessionState(
            phase: LearningSessionPhase.answering,
            question: question,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('study-question-card')), findsOneWidget);
      expect(find.byKey(const Key('study-word-card')), findsNothing);
      expect(find.text('study'), findsNothing);
      expect(find.textContaining('/ˈstʌdi/'), findsNothing);
      expect(find.text('研究'), findsNothing);
      expect(find.byKey(const Key('choice-option-0')), findsOneWidget);
      expect(find.byKey(const Key('choice-option-3')), findsOneWidget);
      expect(find.textContaining('服务响应'), findsNothing);
      expect(find.textContaining('requestId'), findsNothing);
    },
  );

  testWidgets('new word card has one remember button and no rating bar', (
    tester,
  ) async {
    useTallSurface(tester);
    final question = _choiceQuestion();
    final showingWord = _sessionState(
      phase: LearningSessionPhase.showingWord,
      cardState: LearningCardState.newCard,
    );
    final answering = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      learningStage: LearningWordStage.initialCheck,
    );
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        showingWord,
        afterRemember: answering,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('study-word-card')), findsOneWidget);
    expect(find.byKey(const Key('remember-word')), findsOneWidget);
    expect(find.text('开始自测'), findsOneWidget);
    expect(find.byKey(const Key('learning-rating-bar')), findsNothing);
    expect(find.text('再试一次'), findsNothing);
    await tester.tap(find.byKey(const Key('remember-word')));
    await tester.pumpAndSettle();

    expect(controller.rememberCalls, 1);
    expect(find.byKey(const Key('study-word-card')), findsNothing);
    expect(find.byKey(const Key('study-question-card')), findsOneWidget);
    expect(find.text('study'), findsNothing);
    expect(find.textContaining('/ˈstʌdi/'), findsNothing);
    expect(find.text('研究'), findsNothing);
    expect(find.text(question.stem), findsOneWidget);
    expect(find.byKey(const Key('choice-option-0')), findsOneWidget);
  });

  testWidgets('word card offers a mastered action behind a confirm dialog', (
    tester,
  ) async {
    useTallSurface(tester);
    final showingWord = _sessionState(
      phase: LearningSessionPhase.showingWord,
      cardState: LearningCardState.newCard,
    );
    final finished = _sessionState(phase: LearningSessionPhase.finished);
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        showingWord,
        afterMaster: finished,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('master-word')), findsOneWidget);
    await tester.tap(find.byKey(const Key('master-word')));
    await tester.pumpAndSettle();
    expect(find.text('掌握后该单词不再进入学习和复习。'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '掌握'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.masterCalls, 1);
  });
  testWidgets('wrong answer shows reference and continue, not retry', (
    tester,
  ) async {
    useTallSurface(tester);
    final question = _choiceQuestion();
    final wrong = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      lastAnswer: _wrongAnswer(),
      learningStage: LearningWordStage.practice,
    );
    final next = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      learningStage: LearningWordStage.practice,
    );
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        wrong,
        afterContinue: next,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('参考答案'), findsOneWidget);
    expect(find.text('学习'), findsWidgets);
    expect(find.text('study 的意思是学习。'), findsOneWidget);
    expect(find.byKey(const Key('continue-after-answer')), findsOneWidget);
    expect(find.text('继续'), findsOneWidget);
    expect(find.byKey(const Key('retry-answer')), findsNothing);
    expect(find.text('再试一次'), findsNothing);

    await tester.tap(find.byKey(const Key('continue-after-answer')));
    await tester.pumpAndSettle();

    expect(controller.continueCalls, 1);
    expect(find.byKey(const Key('submit-answer')), findsOneWidget);
  });

  testWidgets('wrong choice feedback keeps the submitted option in place', (
    tester,
  ) async {
    useTallSurface(tester);
    final question = const LearningQuestion(
      id: 'question.1',
      wordId: 'word.study',
      type: LearningQuestionType.choice,
      stem: '选择 study 的意思。',
      options: ['学习', '旅行', '唱歌', '吃饭'],
      answers: ['学习'],
      optionWords: ['study', 'travel', 'sing', 'eat'],
    );
    final initial = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      learningStage: LearningWordStage.practice,
    );
    final submitting = initial.copyWith(phase: LearningSessionPhase.loading);
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        initial,
        afterAnswer: submitting,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();

    Finder optionAt(int index) => find.byKey(Key('choice-option-$index'));
    List<String> displayedOptions() => [
      for (var index = 0; index < question.options.length; index++)
        tester
            .widget<Text>(
              find
                  .descendant(of: optionAt(index), matching: find.byType(Text))
                  .first,
            )
            .data!,
    ];

    final originalOrder = displayedOptions();
    final wrongIndex = originalOrder.indexOf('旅行');
    final submit = find.byKey(const Key('submit-answer'));
    await tester.tap(optionAt(wrongIndex));
    await tester.tap(submit);
    await tester.pump();
    expect(controller.answeredOption, 1);
    expect(displayedOptions(), originalOrder);
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);

    controller.show(
      initial.copyWith(
        lastAnswer: _wrongAnswer(
          selectedOptionIndex: controller.answeredOption,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(displayedOptions(), originalOrder);
    expect(
      find.descendant(of: optionAt(wrongIndex), matching: find.text('travel')),
      findsOneWidget,
    );
    expect(find.text('study'), findsNothing);
  });

  testWidgets('Chinese-to-English feedback shows only the missed meaning', (
    tester,
  ) async {
    useTallSurface(tester);
    const pairedChoice = LearningQuestion(
      id: 'paired-choice',
      type: LearningQuestionType.choice,
      stem: '选择 study 的意思。',
      options: ['学习', '旅行', '唱歌'],
      optionWords: ['study', 'travel', 'sing'],
      answers: ['学习'],
    );
    final question = EnglishMeaningChoice.forWord(
      _canonicalWord(questions: [pairedChoice]),
      const [],
    )!;
    final wrong = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      lastAnswer: _wrongAnswer(
        selectedOptionIndex: 1,
        wrongOptionDefinition: '旅行',
      ),
      learningStage: LearningWordStage.practice,
    );
    await tester.pumpWidget(_screenWithSession(wrong));
    await tester.pumpAndSettle();
    expect(find.text('看中文选英文'), findsOneWidget);
    final optionWithMeaning = find.ancestor(
      of: find.text('释义 · 旅行'),
      matching: find.byType(InkWell),
    );
    expect(
      find.descendant(of: optionWithMeaning, matching: find.text('travel')),
      findsOneWidget,
    );
    expect(find.text('释义 · 唱歌'), findsNothing);
  });

  testWidgets('learning progress shows remembered and correct counts', (
    tester,
  ) async {
    useTallSurface(tester);
    final state = _sessionState(
      phase: LearningSessionPhase.answering,
      question: _choiceQuestion(),
      learningStage: LearningWordStage.practice,
      learningCorrectCount: 2,
      phaseCompletedCount: 1,
      phaseTotalCount: 3,
    );
    await tester.pumpWidget(_screenWithSession(state));
    await tester.pumpAndSettle();

    expect(find.text('新词自测 · 已通过 1/3'), findsOneWidget);
    expect(find.text('答对 2/3'), findsOneWidget);
    expect(find.text('默写待完成'), findsOneWidget);
  });

  testWidgets('learning progress shows passed dictation separately', (
    tester,
  ) async {
    useTallSurface(tester);
    final state = _sessionState(
      phase: LearningSessionPhase.answering,
      question: _choiceQuestion(),
      learningStage: LearningWordStage.practice,
      learningCorrectCount: 2,
      learningDictationPassedAt: _now,
      phaseCompletedCount: 0,
      phaseTotalCount: 1,
    );
    await tester.pumpWidget(_screenWithSession(state));
    await tester.pumpAndSettle();

    expect(find.text('答对 2/3'), findsOneWidget);
    expect(find.text('默写已通过'), findsOneWidget);
    expect(find.text('默写待完成'), findsNothing);
  });

  testWidgets('reinforcement progress shows completed count', (tester) async {
    useTallSurface(tester);
    final state = _sessionState(
      phase: LearningSessionPhase.answering,
      question: _choiceQuestion(),
      sessionStage: LearningSessionStage.reinforcement,
      itemType: DailyItemType.review,
      reviewSlot: ReviewQuestionSlot.other,
      phaseCompletedCount: 1,
      phaseTotalCount: 2,
    );
    await tester.pumpWidget(_screenWithSession(state));
    await tester.pumpAndSettle();

    expect(find.text('复习'), findsOneWidget);
    expect(find.text('到期复习 · 已完成 1/2'), findsOneWidget);
    expect(find.textContaining('答对'), findsNothing);
  });

  testWidgets('transition starts reinforcement only once on rapid taps', (
    tester,
  ) async {
    useTallSurface(tester);
    final transitioning = _sessionState(
      phase: LearningSessionPhase.transitioning,
      phaseCompletedCount: 2,
      phaseTotalCount: 2,
    );
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        transitioning,
        afterReinforcement: transitioning,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('今日新词自测已完成'), findsOneWidget);
    expect(find.byKey(const Key('start-reinforcement')), findsOneWidget);
    await tester.tap(find.byKey(const Key('start-reinforcement')));
    await tester.tap(find.byKey(const Key('start-reinforcement')));
    await tester.pumpAndSettle();

    expect(controller.reinforcementCalls, 1);
  });

  testWidgets('dictation question is labelled as dictation', (tester) async {
    useTallSurface(tester);
    const question = LearningQuestion(
      id: 'question.dictation',
      wordId: 'word.study',
      type: LearningQuestionType.dictation,
      stem: '请默写 study。',
      answers: ['study'],
    );
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.answering,
          question: question,
          learningStage: LearningWordStage.initialCheck,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('默写'), findsOneWidget);
    expect(find.text('文本题'), findsNothing);
  });

  testWidgets('persisted non-card stage renders its question', (tester) async {
    useTallSurface(tester);
    final question = _choiceQuestion();
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.showingWord,
          question: question,
          learningStage: LearningWordStage.initialCheck,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('study-question-card')), findsOneWidget);
    expect(find.byKey(const Key('study-word-card')), findsNothing);
    expect(find.byKey(const Key('remember-word')), findsNothing);
    expect(find.text(question.stem), findsOneWidget);
  });

  testWidgets('same question resets after a new correct attempt', (
    tester,
  ) async {
    useTallSurface(tester);
    final question = _choiceQuestion();
    final initial = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      learningStage: LearningWordStage.practice,
    );
    final nextAttempt = initial.copyWith(
      lastAnswer: _correctAnswer(attemptId: 'attempt.next'),
    );
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        initial,
        afterAnswer: nextAttempt,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('choice-option-0')));
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pumpAndSettle();
    expect(controller.answerCalls, 1);
    expect(find.byKey(const Key('submit-answer')), findsOneWidget);

    await tester.tap(find.byKey(const Key('choice-option-0')));
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pumpAndSettle();
    expect(controller.answerCalls, 2);
  });

  testWidgets('same review question can be answered again after continue', (
    tester,
  ) async {
    useTallSurface(tester);
    final question = _choiceQuestion();
    final initial = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      sessionStage: LearningSessionStage.reinforcement,
      itemType: DailyItemType.review,
      reviewSlot: ReviewQuestionSlot.other,
    );
    final wrong = initial.copyWith(
      lastAnswer: _wrongAnswer(itemType: DailyItemType.review),
    );
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        initial,
        afterAnswer: wrong,
        afterContinue: initial,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('choice-option-1')));
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pumpAndSettle();
    expect(controller.answerCalls, 1);
    expect(find.byKey(const Key('continue-after-answer')), findsOneWidget);

    await tester.tap(find.byKey(const Key('continue-after-answer')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('submit-answer')), findsOneWidget);

    await tester.tap(find.byKey(const Key('choice-option-0')));
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pumpAndSettle();
    expect(controller.answerCalls, 2);
  });

  testWidgets('correct answer advances to the next question', (tester) async {
    useTallSurface(tester);
    final first = _choiceQuestion();
    final second = _choiceQuestion(number: 2);
    final initial = _sessionState(
      phase: LearningSessionPhase.answering,
      question: first,
      learningStage: LearningWordStage.practice,
    );
    final next = _sessionState(
      phase: LearningSessionPhase.answering,
      question: second,
      learningStage: LearningWordStage.practice,
    );
    await tester.pumpWidget(_screenWithSession(initial, afterAnswer: next));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('choice-option-0')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pumpAndSettle();

    expect(find.text(second.stem), findsOneWidget);
    expect(find.text(first.stem), findsNothing);
  });

  testWidgets('text answer is submitted through the local controller', (
    tester,
  ) async {
    useTallSurface(tester);
    const question = LearningQuestion(
      id: 'question.text',
      wordId: 'word.study',
      type: LearningQuestionType.fillBlank,
      stem: 'I ___ English every day.',
      answers: ['study'],
    );
    final initial = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      learningStage: LearningWordStage.practice,
    );
    final next = _sessionState(
      phase: LearningSessionPhase.finished,
      question: question,
      learningStage: LearningWordStage.practice,
    );
    await tester.pumpWidget(_screenWithSession(initial, afterAnswer: next));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('text-answer')), 'study');
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pumpAndSettle();

    expect(find.text('今日结算'), findsOneWidget);
  });

  testWidgets('active session restarts when the local context is stale', (
    tester,
  ) async {
    useTallSurface(tester);
    final staleQuestion = _choiceQuestion();
    final currentQuestion = _choiceQuestion(number: 2);
    final stale = _sessionState(
      phase: LearningSessionPhase.answering,
      question: staleQuestion,
      learningStage: LearningWordStage.practice,
    );
    final current = _sessionState(
      phase: LearningSessionPhase.answering,
      question: currentQuestion,
      learningStage: LearningWordStage.practice,
    );
    await tester.pumpWidget(_screenWithSession(stale, afterEnsure: current));
    await tester.pumpAndSettle();

    expect(find.text(staleQuestion.stem), findsNothing);
    expect(find.text(currentQuestion.stem), findsOneWidget);
    expect(find.byKey(const Key('choice-option-0')), findsOneWidget);
  });

  testWidgets('finished session starts a new local run', (tester) async {
    useTallSurface(tester);
    final question = _choiceQuestion();
    final finished = _sessionState(phase: LearningSessionPhase.finished);
    final nextRun = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      learningStage: LearningWordStage.practice,
    );
    await tester.pumpWidget(_screenWithSession(finished, afterStart: nextRun));
    await tester.pumpAndSettle();

    expect(find.text(question.stem), findsOneWidget);
    expect(find.byKey(const Key('choice-option-0')), findsOneWidget);
  });

  testWidgets('no review words shows the finished page', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithSession(_sessionState(phase: LearningSessionPhase.finished)),
    );
    await tester.pumpAndSettle();

    expect(find.text('今日结算'), findsOneWidget);
    expect(find.text('今日任务已完成，正在整理本地学习记录。'), findsOneWidget);
    expect(find.byKey(const Key('start-reinforcement')), findsNothing);
  });

  testWidgets('all questions complete finishing the day', (tester) async {
    useTallSurface(tester);
    var finished = false;
    final question = _choiceQuestion();
    final initial = _sessionState(
      phase: LearningSessionPhase.answering,
      question: question,
      learningStage: LearningWordStage.practice,
    );
    final complete = _sessionState(
      phase: LearningSessionPhase.finished,
      question: question,
      learningStage: LearningWordStage.practice,
    ).copyWith(completedCount: 1);
    await tester.pumpWidget(
      _screenWithSession(
        initial,
        afterAnswer: complete,
        onFinished: () => finished = true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('choice-option-0')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('submit-answer')));
    await tester.pumpAndSettle();

    expect(finished, isTrue);
    expect(find.text('今日结算'), findsOneWidget);
  });

  testWidgets('app resume reloads the study date across midnight', (
    tester,
  ) async {
    useTallSurface(tester);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = _MutableLearningClock(_now);
    final library = LearningLibraryRepository(db, clock: clock);
    await library.applyContentImport(
      ContentImportPlan.unchecked(
        LearningContentFile(
          packs: [
            LearningPack(
              id: _packId,
              version: 1,
              title: 'Study',
              language: const LearningLanguage(code: 'en', name: 'English'),
              words: [
                _word(
                  questions: [
                    _choiceQuestion(),
                    LearningQuestion(
                      id: 'question.fill',
                      type: LearningQuestionType.fillBlank,
                      formKey: 'base',
                      stem: 'Write the base form: ___',
                      answers: const ['study'],
                    ),
                    LearningQuestion(
                      id: 'question.dictation',
                      type: LearningQuestionType.dictation,
                      formKey: 'base',
                      stem: 'Spell the base form.',
                      answers: const ['study'],
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
    await library.savePlan(
      materialIds: const [_packId],
      languageCode: 'en',
      dailyNewCount: 10,
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(clock),
        wordPronouncerProvider.overrideWithValue(_RecordingPronouncer()),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const LearningSessionScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      container.read(learningSessionProvider).today!.localDate,
      '2026-10-22',
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    clock.advance(const Duration(days: 1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    final resumed = container.read(learningSessionProvider);
    expect(resumed.today!.localDate, '2026-10-23');
    expect(resumed.phase, LearningSessionPhase.showingWord);
  });
  testWidgets('dictation question shows meaning and hides spelling', (
    tester,
  ) async {
    useTallSurface(tester);
    final question = LearningQuestion(
      id: 'question.dictation',
      wordId: 'word.study',
      type: LearningQuestionType.dictation,
      stem: '听音频，输入你听到的单词。',
      answers: const ['study'],
      formKey: 'base',
    );
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.answering,
          question: question,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final card = find.byKey(const Key('study-question-card'));
    expect(find.text('请默写单词原型'), findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.text('verb')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('学习')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.text('研究')),
      findsOneWidget,
    );
    expect(find.text('study'), findsNothing);
    expect(find.text('/ˈstʌdi/'), findsNothing);
    expect(find.textContaining('She studies'), findsNothing);
  });

  testWidgets('choice question keeps current layout', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.answering,
          question: _choiceQuestion(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('选择 study 的意思。'), findsOneWidget);
    expect(find.text('研究'), findsNothing);
    expect(find.byKey(const Key('study-question-card')), findsOneWidget);
  });
  testWidgets('word card auto speaks headword once', (tester) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer();
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(phase: LearningSessionPhase.showingWord),
        pronouncer: pronouncer,
      ),
    );
    await tester.pumpAndSettle();

    expect(pronouncer.spoken, ['study']);
    expect(find.byKey(const Key('study-play-audio')), findsOneWidget);
  });

  testWidgets('word card regenerates pronunciation on explicit action', (
    tester,
  ) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer();
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(phase: LearningSessionPhase.showingWord),
        pronouncer: pronouncer,
      ),
    );
    await tester.pumpAndSettle();

    expect(pronouncer.regenerated, [false]);
    await tester.tap(find.byKey(const Key('study-regenerate-audio')));
    await tester.pumpAndSettle();

    expect(pronouncer.spoken, ['study', 'study']);
    expect(pronouncer.regenerated, [false, true]);
  });

  testWidgets('word card shows loading and disables replay while starting', (
    tester,
  ) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer(gate: true);
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(phase: LearningSessionPhase.showingWord, appearanceId: 1),
        pronouncer: pronouncer,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('正在生成发音…'), findsOneWidget);
    final button = tester.widget<OutlinedButton>(
      find.byKey(const Key('study-play-audio')),
    );
    expect(button.onPressed, isNull);

    pronouncer.release();
    await tester.pumpAndSettle();
    expect(find.text('重听发音'), findsOneWidget);
  });

  testWidgets('missing key shows configuration message and retry label', (
    tester,
  ) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer(
      result: const WordPronunciationResult(
        status: WordPronunciationStatus.missingKey,
        message: '请先在 AI 语音设置中配置 MiMo API Key。',
      ),
    );
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(phase: LearningSessionPhase.showingWord, appearanceId: 1),
        pronouncer: pronouncer,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('请先在 AI 语音设置中配置 MiMo API Key。'), findsOneWidget);
    expect(find.text('重试发音'), findsOneWidget);
  });

  testWidgets('appearance change auto speaks again but rebuild does not', (
    tester,
  ) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer();
    late _HarnessSessionController controller;
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(phase: LearningSessionPhase.showingWord, appearanceId: 1),
        pronouncer: pronouncer,
        onController: (value) => controller = value,
      ),
    );
    await tester.pumpAndSettle();
    expect(pronouncer.spoken, ['study']);

    await tester.pump();
    expect(pronouncer.spoken, ['study']);

    controller.show(
      _sessionState(phase: LearningSessionPhase.showingWord, appearanceId: 2),
    );
    await tester.pumpAndSettle();
    expect(pronouncer.spoken, ['study', 'study']);
  });

  testWidgets('word card shows example sentences', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.showingWord,
          examples: const [
            LearningExample(text: 'She studies.', translation: '她在学习。'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('She studies.'), findsOneWidget);
    expect(find.text('她在学习。'), findsOneWidget);
    expect(find.byKey(const Key('study-word-card')), findsOneWidget);
  });

  testWidgets('non-base dictation has no pronunciation prompt', (tester) async {
    useTallSurface(tester);
    final question = LearningQuestion(
      id: 'question.dictation.past',
      wordId: 'word.study',
      type: LearningQuestionType.dictation,
      stem: '请默写过去式。',
      answers: const ['studied'],
      formKey: 'past',
    );
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.answering,
          question: question,
          forms: const [
            LearningForm(key: 'base', text: 'study'),
            LearningForm(key: 'past', text: 'studied'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('study-play-audio')), findsNothing);
  });

  testWidgets('base dictation auto speaks the headword and supports replay', (
    tester,
  ) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer();
    final question = LearningQuestion(
      id: 'question.dictation.base',
      wordId: 'word.study',
      type: LearningQuestionType.dictation,
      stem: '听音频，输入你听到的单词。',
      answers: const ['study'],
      formKey: 'base',
    );
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.answering,
          question: question,
          forms: const [
            LearningForm(key: 'base', text: 'study'),
            LearningForm(key: 'past', text: 'studied'),
          ],
        ),
        pronouncer: pronouncer,
      ),
    );
    await tester.pumpAndSettle();

    expect(pronouncer.spoken, ['study']);

    await tester.tap(find.byKey(const Key('study-play-audio')));
    await tester.pumpAndSettle();

    expect(pronouncer.spoken, ['study', 'study']);
  });

  testWidgets('non-dictation questions do not auto speak', (tester) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer();
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(
          phase: LearningSessionPhase.answering,
          question: _choiceQuestion(),
        ),
        pronouncer: pronouncer,
      ),
    );
    await tester.pumpAndSettle();

    expect(pronouncer.spoken, isEmpty);
    expect(find.byKey(const Key('study-play-audio')), findsNothing);
  });

  testWidgets('tts failure does not break the session', (tester) async {
    useTallSurface(tester);
    final pronouncer = _RecordingPronouncer(
      error: MissingPluginException('no tts engine'),
    );
    await tester.pumpWidget(
      _screenWithSession(
        _sessionState(phase: LearningSessionPhase.showingWord),
        pronouncer: pronouncer,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('study'), findsOneWidget);
    expect(find.byKey(const Key('remember-word')), findsOneWidget);

    await tester.tap(find.byKey(const Key('study-play-audio')));
    await tester.pumpAndSettle();

    expect(find.text('study'), findsOneWidget);
  });
}

class _RecordingPronouncer implements WordPronouncer {
  _RecordingPronouncer({
    this.error,
    this.result = const WordPronunciationResult(
      status: WordPronunciationStatus.played,
    ),
    this.gate = false,
  });

  final Object? error;
  final WordPronunciationResult result;
  final bool gate;
  final List<String> spoken = <String>[];
  final List<bool> regenerated = <bool>[];
  final Completer<void> _released = Completer<void>();
  int stops = 0;

  @override
  Future<WordPronunciationResult> speak(String text, {String? languageCode}) {
    return _record(text, regenerate: false);
  }

  @override
  Future<WordPronunciationResult> regenerate(
    String text, {
    String? languageCode,
  }) {
    return _record(text, regenerate: true);
  }

  Future<WordPronunciationResult> _record(
    String text, {
    required bool regenerate,
  }) async {
    spoken.add(text);
    regenerated.add(regenerate);
    if (gate) {
      await _released.future;
    }
    if (error != null) {
      throw error!;
    }
    return result;
  }

  void release() {
    if (!_released.isCompleted) {
      _released.complete();
    }
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> prefetch(String text, {String? languageCode}) async {}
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
