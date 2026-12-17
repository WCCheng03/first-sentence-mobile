import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/diagnostics/performance_tracker.dart';

import '../data/learning_library_repository.dart';
import '../data/mastered_word_store.dart';
import '../data/study_repository.dart';
import '../domain/canonical_words.dart';
import '../domain/daily_learning_scheduler.dart';
import '../domain/english_meaning_choice.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_errors.dart';
import '../domain/learning_models.dart';
import '../domain/study_schedule.dart';

/// Visible phase of one local study session.
enum LearningSessionPhase {
  idle,
  loading,
  showingWord,
  answering,
  transitioning,
  finished,
  error,

  /// The current plan has no resource materials; no queue may be prepared
  /// until the user reselects materials for the plan.
  needsMaterials,
}

/// Which half of the daily session is active.
enum LearningSessionStage { learning, reinforcement }

/// One queued reinforcement question: a fixed slot of a fixed review word.
class _ReviewEntry {
  const _ReviewEntry({
    required this.wordKey,
    required this.slot,
    required this.questionKey,
  });

  final String wordKey;
  final ReviewQuestionSlot slot;
  final String questionKey;
}

/// Immutable state for the two-phase local learning flow.
class LearningSessionState {
  LearningSessionState({
    this.phase = LearningSessionPhase.idle,
    this.stage = LearningSessionStage.learning,
    this.plan,
    this.today,
    this.currentItem,
    this.word,
    this.card,
    this.question,
    this.itemIndex = 0,
    this.itemCount = 0,
    this.completedCount = 0,
    this.totalCount = 0,
    this.phaseCompletedCount = 0,
    this.phaseTotalCount = 0,
    this.learningCorrectCount = 0,
    this.currentReviewSlot,
    this.lastAnswer,
    this.error,
    this.errorMessage,
    this.pronunciationAppearanceId = 0,
    List<LearningValidationError> errors = const [],
  }) : errors = List.unmodifiable(errors);

  final LearningSessionPhase phase;

  /// Active half of the daily session.
  final LearningSessionStage stage;
  final LearningPlan? plan;
  final StudyDay? today;
  final DailyStudyItemView? currentItem;
  final CanonicalWord? word;
  final LearningCard? card;
  final LearningQuestion? question;

  final int itemIndex;
  final int itemCount;
  final int completedCount;
  final int totalCount;

  /// Completed items inside the active phase.
  final int phaseCompletedCount;

  /// Total items inside the active phase.
  final int phaseTotalCount;

  /// Persisted correct-answer count of the current new word.
  final int learningCorrectCount;

  /// Fixed slot of the current reinforcement question.
  final ReviewQuestionSlot? currentReviewSlot;

  final AnswerWriteResult? lastAnswer;
  final Object? error;
  final String? errorMessage;
  final int pronunciationAppearanceId;
  final List<LearningValidationError> errors;

  bool get idle => phase == LearningSessionPhase.idle;
  bool get loading => phase == LearningSessionPhase.loading;
  bool get success => phase == LearningSessionPhase.finished;
  bool get hasError => phase == LearningSessionPhase.error || error != null;
  bool get busy => loading;
  bool get wrongAnswer => lastAnswer != null && !lastAnswer!.correct;
  bool get learningDictationPassed =>
      currentItem?.item.learningDictationPassedAt != null;
  String? get referenceAnswer => lastAnswer?.referenceAnswer;
  String? get explanation => wrongAnswer ? question?.explanation : null;
  CanonicalWord? get currentWord => word;
  LearningCard? get currentCard => card;
  LearningQuestion? get currentQuestion => question;

  /// Next unseen new-word card that will be shown after the current item.
  /// Used to warm its pronunciation audio before it appears.
  CanonicalWord? get nextPronunciationWord {
    final day = today;
    final current = currentItem;
    if (day == null || current == null) {
      return null;
    }
    for (final view in day.newItems) {
      if (view.item.status != DailyItemStatus.pending ||
          view.item.learningStage != LearningWordStage.card ||
          view.wordKey == current.wordKey) {
        continue;
      }
      return view.word;
    }
    return null;
  }

  LearningSessionState copyWith({
    LearningSessionPhase? phase,
    LearningSessionStage? stage,
    LearningPlan? plan,
    bool clearPlan = false,
    StudyDay? today,
    bool clearToday = false,
    DailyStudyItemView? currentItem,
    bool clearCurrentItem = false,
    CanonicalWord? word,
    bool clearWord = false,
    LearningCard? card,
    bool clearCard = false,
    LearningQuestion? question,
    bool clearQuestion = false,
    int? itemIndex,
    int? itemCount,
    int? completedCount,
    int? totalCount,
    int? phaseCompletedCount,
    int? phaseTotalCount,
    int? learningCorrectCount,
    ReviewQuestionSlot? currentReviewSlot,
    AnswerWriteResult? lastAnswer,
    bool clearLastAnswer = false,
    Object? error = _unset,
    String? errorMessage,
    int? pronunciationAppearanceId,
    List<LearningValidationError>? errors,
  }) {
    return LearningSessionState(
      phase: phase ?? this.phase,
      stage: stage ?? this.stage,
      plan: clearPlan ? null : (plan ?? this.plan),
      today: clearToday ? null : (today ?? this.today),
      currentItem: clearCurrentItem ? null : (currentItem ?? this.currentItem),
      word: clearWord ? null : (word ?? this.word),
      card: clearCard ? null : (card ?? this.card),
      question: clearQuestion ? null : (question ?? this.question),
      itemIndex: itemIndex ?? this.itemIndex,
      itemCount: itemCount ?? this.itemCount,
      completedCount: completedCount ?? this.completedCount,
      totalCount: totalCount ?? this.totalCount,
      phaseCompletedCount: phaseCompletedCount ?? this.phaseCompletedCount,
      phaseTotalCount: phaseTotalCount ?? this.phaseTotalCount,
      learningCorrectCount: learningCorrectCount ?? this.learningCorrectCount,
      currentReviewSlot: currentReviewSlot ?? this.currentReviewSlot,
      lastAnswer: clearLastAnswer ? null : (lastAnswer ?? this.lastAnswer),
      error: identical(error, _unset) ? this.error : error,
      errorMessage: errorMessage,
      pronunciationAppearanceId:
          pronunciationAppearanceId ?? this.pronunciationAppearanceId,
      errors: errors ?? this.errors,
    );
  }

  static const Object _unset = Object();
}

/// Drives the two-phase daily session: new words first, then due reviews.
class LearningSessionController extends StateNotifier<LearningSessionState> {
  LearningSessionController({
    required this._library,
    required this._study,
    required this._mastered,
    required this._clock,
    DailyLearningScheduler? scheduler,
    this._onTrace,
  }) : _scheduler = scheduler ?? DailyLearningScheduler(),
       super(LearningSessionState());

  final LearningLibraryRepository _library;
  final StudyRepository _study;
  final MasteredWordStore _mastered;
  final LearningClock _clock;
  final DailyLearningScheduler _scheduler;
  final PerformanceTraceStarter? _onTrace;

  /// Reinforcement questions still waiting this round, in play order.
  List<_ReviewEntry> _reviewQueue = const [];

  /// Remaining practice-round keys of the current learning round.
  List<String> _practiceRound = const [];

  /// Word asked in the previous practice or interleaved question, so the next
  /// practice selection avoids repeating it when another candidate exists.
  String? _lastPracticeWordKey;

  /// The `afterInitialCheck` word whose interleave completion is waiting for
  /// the interleaved question's feedback.
  String? _postInitialWordKey;

  bool _busy = false;
  bool _checkingContext = false;
  int _appearanceSerial = 0;
  final _englishMeaningChoices = <String, EnglishMeaningChoice?>{};

  /// Starts when idle/finished, and restarts an active queue when the plan
  /// filter or local study date changed while this persistent controller was
  /// away. A same-context active session resumes from persisted item state.
  Future<void> ensureCurrentContext() async {
    if (_busy || _checkingContext) {
      return;
    }
    final current = state;
    if (current.idle || current.phase == LearningSessionPhase.finished) {
      await start();
      return;
    }

    _checkingContext = true;
    try {
      final plan = await _library.currentPlan();
      // A plan without usable selected materials must not reconcile or
      // rebuild today's queue, no matter how the session screen was reached.
      if (plan != null && !await _library.hasValidPlanMaterials(plan)) {
        state = LearningSessionState(
          phase: LearningSessionPhase.needsMaterials,
        );
        return;
      }
      final localDate = _clock.localDate(_clock.nowUtc());
      final planChanged =
          plan != null &&
          (current.plan == null || !_samePlanContext(current.plan!, plan));
      final localDateChanged = localDate != current.today?.localDate;
      var preparedDayChanged = false;
      if (!planChanged && !localDateChanged && plan != null) {
        final persistedDay = await _study.loadPreparedDay(
          plan: plan,
          localDate: localDate,
        );
        preparedDayChanged = !_sameDaySnapshot(current.today, persistedDay);
      }
      if (current.plan?.id != plan?.id ||
          planChanged ||
          localDateChanged ||
          preparedDayChanged) {
        await start();
      }
    } on Object catch (error) {
      _fail(error);
    } finally {
      _checkingContext = false;
    }
  }

  /// Forces the persistent controller to reload after a library mutation.
  ///
  /// Unlike [ensureCurrentContext], this also restarts when material content
  /// changed without changing the plan signature. It is a no-op when no plan
  /// exists or the controller is already processing a transition.
  Future<void> refreshAfterLibraryChange() async {
    if (_busy || _checkingContext) {
      return;
    }
    try {
      final plan = await _library.currentPlan();
      if (plan == null) {
        if (!state.idle) {
          state = LearningSessionState();
        }
        return;
      }
      await start();
    } on Object catch (error) {
      _fail(error);
    }
  }

  /// Loads the current single plan's frozen day and opens the first pending
  /// action. New words open the learning phase; without new words but with due
  /// reviews the reinforcement phase starts directly.
  Future<void> start() async {
    if (_busy) {
      return;
    }
    final trace = _onTrace?.call('learningSessionStart', const {});
    final previousPlan = state.plan;
    final previousLocalDate = state.today?.localDate;
    final previousStage = state.stage;
    _busy = true;
    _resetQueues();
    state = LearningSessionState(phase: LearningSessionPhase.loading);
    try {
      final plan = await _library.currentPlan();
      if (plan == null) {
        throw StateError('No local learning plan exists.');
      }
      if (!await _library.hasValidPlanMaterials(plan)) {
        state = LearningSessionState(
          phase: LearningSessionPhase.needsMaterials,
        );
        trace?.finish();
        return;
      }
      // loadOrCreateDay prepares or reconciles the frozen queue atomically.
      // Keeping that work in one call avoids loading the complete catalog twice.
      final today = await _study.loadOrCreateDay(plan: plan, clock: _clock);
      final resumesSameLearningContext =
          previousStage == LearningSessionStage.learning &&
          previousPlan != null &&
          _samePlanContext(previousPlan, plan) &&
          previousLocalDate == today.localDate;
      if (!resumesSameLearningContext) {
        _lastPracticeWordKey = null;
      }
      final pendingNew = _pending(today.newItems);
      if (_lastPracticeWordKey == null) {
        final practiceWordKeys = pendingNew
            .where(
              (view) => view.item.learningStage == LearningWordStage.practice,
            )
            .map((view) => view.wordKey)
            .toList(growable: false);
        if (practiceWordKeys.isNotEmpty) {
          _lastPracticeWordKey = await _study.latestAttemptWordKey(
            planId: plan.id,
            canonicalWordKeys: practiceWordKeys,
          );
        }
      }
      final pendingReview = _pending(_reinforcementItems(today));
      if (pendingNew.isNotEmpty) {
        state = _baseState(
          plan: plan,
          today: today,
          stage: LearningSessionStage.learning,
          phase: LearningSessionPhase.loading,
        );
        await _advanceSession();
      } else if (pendingReview.isNotEmpty) {
        state = _baseState(
          plan: plan,
          today: today,
          stage: LearningSessionStage.reinforcement,
          phase: LearningSessionPhase.loading,
        );
        await _beginReinforcement(plan: plan, today: today);
      } else {
        state = _baseState(
          plan: plan,
          today: today,
          stage: LearningSessionStage.learning,
          phase: LearningSessionPhase.finished,
        );
      }
      trace?.finish();
    } on Object catch (error) {
      trace?.cancel();
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Confirms the current new-word card and immediately shows its initial
  /// dictation. This replaces the old self-rating flow.
  Future<void> remember() async {
    if (_busy || state.phase != LearningSessionPhase.showingWord) {
      return;
    }
    final plan = state.plan;
    final currentItem = state.currentItem;
    final today = state.today;
    if (plan == null || currentItem == null || today == null) {
      return;
    }

    _busy = true;
    state = state.copyWith(
      phase: LearningSessionPhase.loading,
      clearLastAnswer: true,
      error: null,
      errorMessage: null,
      errors: const [],
    );
    try {
      if (!await _isWriteContextCurrent(plan: plan, today: today)) {
        _busy = false;
        await start();
        return;
      }
      final updatedItem = await _study.beginLearningWord(
        planId: plan.id,
        localDate: today.localDate,
        canonicalWordKey: currentItem.wordKey,
        changedAt: _clock.nowUtc(),
      );
      _replaceTodayItem(updatedItem);
      final view = _viewFor(currentItem.wordKey);
      if (view == null) {
        throw StateError(
          'Daily item ${currentItem.wordKey} disappeared after beginLearningWord.',
        );
      }
      _showLearningQuestion(view, _scheduler.pickInitialCheck(view.word));
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Marks the currently shown new word as globally mastered.
  ///
  /// The word stops being scheduled for this and any other plan; today's
  /// unstarted items for it are dropped and the session reloads. This is a
  /// no-op outside the showing-word phase.
  Future<void> masterCurrentWord() async {
    if (_busy || state.phase != LearningSessionPhase.showingWord) {
      return;
    }
    final plan = state.plan;
    final currentItem = state.currentItem;
    final word = state.word;
    final today = state.today;
    if (plan == null || currentItem == null || word == null || today == null) {
      return;
    }
    if (currentItem.item.itemType != DailyItemType.newItem) {
      return;
    }

    _busy = true;
    state = state.copyWith(
      phase: LearningSessionPhase.loading,
      clearLastAnswer: true,
      error: null,
      errorMessage: null,
      errors: const [],
    );
    try {
      if (!await _isWriteContextCurrent(plan: plan, today: today)) {
        _busy = false;
        await start();
        return;
      }
      await _mastered.markMastered(
        canonicalWordKey: currentItem.wordKey,
        languageCode: word.languageCode,
        masteredAt: _clock.nowUtc(),
      );
      await _study.removePendingItemsForWord(currentItem.wordKey);
      _busy = false;
      await start();
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Opens the reinforcement phase after the learning phase transitioned.
  Future<void> beginReinforcement() async {
    if (_busy || state.phase != LearningSessionPhase.transitioning) {
      return;
    }
    final plan = state.plan;
    final today = state.today;
    if (plan == null || today == null) {
      return;
    }
    _busy = true;
    state = state.copyWith(
      phase: LearningSessionPhase.loading,
      error: null,
      errorMessage: null,
      errors: const [],
    );
    try {
      if (!await _isWriteContextCurrent(plan: plan, today: today)) {
        _busy = false;
        await start();
        return;
      }
      await _beginReinforcement(plan: plan, today: today);
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Grades one question. Learning answers go to the learning transaction,
  /// reinforcement answers to the fixed review slot. A wrong answer keeps the
  /// question on screen until [continueAfterWrong].
  Future<void> answer({String? text, int? optionIndex}) async {
    if (_busy ||
        state.phase != LearningSessionPhase.answering ||
        state.wrongAnswer) {
      return;
    }
    final plan = state.plan;
    final currentItem = state.currentItem;
    final currentQuestion = state.currentQuestion;
    final today = state.today;
    if (plan == null ||
        currentItem == null ||
        currentQuestion == null ||
        today == null) {
      return;
    }

    _busy = true;
    state = state.copyWith(
      phase: LearningSessionPhase.loading,
      clearLastAnswer: true,
      error: null,
      errorMessage: null,
      errors: const [],
    );
    try {
      // A screen can sit across midnight. Revalidate the persisted plan and
      // local date before grading so a stale action cannot write to yesterday.
      if (!await _isWriteContextCurrent(plan: plan, today: today)) {
        _busy = false;
        await start();
        return;
      }
      final AnswerWriteResult result;
      if (currentItem.item.itemType == DailyItemType.newItem) {
        if (currentItem.item.learningStage == LearningWordStage.card ||
            currentItem.item.learningStage == LearningWordStage.relearn) {
          throw StateError(
            'Word ${currentItem.wordKey} must begin learning before answers.',
          );
        }
        result = await _study.submitLearningAnswer(
          plan: plan,
          canonicalWordKey: currentItem.wordKey,
          canonicalQuestionKey: currentQuestion.id,
          presentedQuestion: currentQuestion,
          localDate: today.localDate,
          answerText: text,
          optionIndex: optionIndex,
          answeredAt: _clock.nowUtc(),
        );
      } else {
        final slot = state.currentReviewSlot;
        if (slot == null) {
          throw StateError(
            'Review question for ${currentItem.wordKey} has no fixed slot.',
          );
        }
        result = await _study.submitReviewAnswer(
          plan: plan,
          canonicalWordKey: currentItem.wordKey,
          slot: slot,
          canonicalQuestionKey: currentQuestion.id,
          meaningChoice: currentQuestion is EnglishMeaningChoice
              ? currentQuestion
              : null,
          localDate: today.localDate,
          answerText: text,
          optionIndex: optionIndex,
          answeredAt: _clock.nowUtc(),
        );
      }
      _replaceTodayItem(result.item);
      if (result.correct) {
        // Keep the successful attempt visible in state as the session advances.
        state = state.copyWith(lastAnswer: result);
      }
      if (!result.correct) {
        state = state.copyWith(
          phase: LearningSessionPhase.answering,
          lastAnswer: result,
          error: null,
          errorMessage: null,
          errors: const [],
        );
        return;
      }
      await _completePendingInterleave();
      await _advanceSession();
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Leaves the wrong-answer feedback and advances to the next queued action.
  ///
  /// Wrong reinforcement questions requeue to the end only now, after the user
  /// confirmed the feedback. A wrong interleaved learning question completes
  /// the pending interleave before advancing.
  Future<void> continueAfterWrong() async {
    if (_busy || !state.wrongAnswer) {
      return;
    }
    final currentItem = state.currentItem;
    final currentQuestion = state.currentQuestion;
    final slot = state.currentReviewSlot;
    final postInitialKey = _postInitialWordKey;
    _busy = true;
    state = state.copyWith(
      phase: LearningSessionPhase.answering,
      clearLastAnswer: true,
      error: null,
      errorMessage: null,
      errors: const [],
    );
    try {
      final plan = state.plan!;
      final today = state.today!;
      if (!await _isWriteContextCurrent(plan: plan, today: today)) {
        _busy = false;
        await start();
        return;
      }
      if (currentItem != null &&
          currentQuestion != null &&
          slot != null &&
          currentItem.item.itemType == DailyItemType.review) {
        _reviewQueue = [
          ..._reviewQueue,
          _ReviewEntry(
            wordKey: currentItem.wordKey,
            slot: slot,
            questionKey: currentQuestion.id,
          ),
        ];
      } else if (postInitialKey != null) {
        final updated = await _study.completeInitialInterleave(
          planId: plan.id,
          localDate: today.localDate,
          canonicalWordKey: postInitialKey,
          changedAt: _clock.nowUtc(),
        );
        _replaceTodayItem(updated);
        _postInitialWordKey = null;
      }
      await _advanceSession();
    } on Object catch (error) {
      _fail(error);
    } finally {
      _busy = false;
    }
  }

  /// Moves to the local completion state after the queued items are done.
  Future<void> finish() async {
    if (_busy) {
      return;
    }
    state = state.copyWith(
      phase: LearningSessionPhase.finished,
      clearLastAnswer: true,
      error: null,
      errorMessage: null,
      errors: const [],
    );
  }

  /// Completes the pending `afterInitialCheck` interleave, if any. Called
  /// after the interleaved question's feedback, whether it was correct
  /// (before advancing) or wrong (inside [continueAfterWrong]).
  Future<void> _completePendingInterleave() async {
    final postInitialKey = _postInitialWordKey;
    if (postInitialKey == null) {
      return;
    }
    final plan = state.plan!;
    final today = state.today!;
    final updated = await _study.completeInitialInterleave(
      planId: plan.id,
      localDate: today.localDate,
      canonicalWordKey: postInitialKey,
      changedAt: _clock.nowUtc(),
    );
    _replaceTodayItem(updated);
    _postInitialWordKey = null;
  }

  /// Picks and shows the next action of the active stage.
  Future<void> _advanceSession() async {
    final plan = state.plan;
    final today = state.today;
    if (plan == null || today == null) {
      throw StateError('The session has no current plan or day.');
    }
    if (state.stage == LearningSessionStage.reinforcement) {
      _showNextReviewEntry(plan: plan, today: today);
      return;
    }

    final pendingNew = _pending(today.newItems);

    // 1. A relearn card restarts the word from its initial check.
    final relearn = _firstWhere(
      pendingNew,
      (view) => view.item.learningStage == LearningWordStage.relearn,
    );
    if (relearn != null) {
      _showLearningCard(relearn);
      return;
    }

    // 2. One interleaved question for an earlier word before the next card.
    final afterInitialCheck = _firstWhere(
      pendingNew,
      (view) => view.item.learningStage == LearningWordStage.afterInitialCheck,
    );
    if (afterInitialCheck != null) {
      final candidates = pendingNew
          .where(
            (view) =>
                view.item.learningStage == LearningWordStage.practice &&
                view.wordKey != afterInitialCheck.wordKey,
          )
          .toList();
      if (candidates.isEmpty) {
        final updated = await _study.completeInitialInterleave(
          planId: plan.id,
          localDate: today.localDate,
          canonicalWordKey: afterInitialCheck.wordKey,
          changedAt: _clock.nowUtc(),
        );
        _replaceTodayItem(updated);
        await _advanceSession();
        return;
      }
      final source = _scheduler.shuffled(candidates).first;
      _lastPracticeWordKey = source.wordKey;
      _postInitialWordKey = afterInitialCheck.wordKey;
      await _showLearningPractice(source);
      return;
    }

    // 3. The next unseen new word card.
    final card = _firstWhere(
      pendingNew,
      (view) => view.item.learningStage == LearningWordStage.card,
    );
    if (card != null) {
      _showLearningCard(card);
      return;
    }

    // 4. A persisted initial check resumes its dictation after a restart.
    final initialCheck = _firstWhere(
      pendingNew,
      (view) => view.item.learningStage == LearningWordStage.initialCheck,
    );
    if (initialCheck != null) {
      _showLearningQuestion(
        initialCheck,
        _scheduler.pickInitialCheck(initialCheck.word),
      );
      return;
    }

    // 5. Round practice over every word still waiting for correct answers.
    final missingDictation = _firstWhere(
      pendingNew,
      (view) =>
          view.item.learningCorrectCount >= 3 &&
          view.item.learningDictationPassedAt == null,
    );
    if (missingDictation != null) {
      _showLearningQuestion(
        missingDictation,
        _scheduler.pickLearningDictation(missingDictation.word),
      );
      return;
    }

    // 6. Round practice over every word still waiting for correct answers.
    final practice = pendingNew
        .where((view) => view.item.learningStage == LearningWordStage.practice)
        .toList();
    if (practice.isNotEmpty) {
      await _showPracticeQuestion(practice);
      return;
    }

    // Learning finished: transition to reinforcement or finish directly.
    if (_pending(_reinforcementItems(today)).isNotEmpty) {
      state = state.copyWith(
        phase: LearningSessionPhase.transitioning,
        clearQuestion: true,
        clearLastAnswer: true,
        error: null,
        errorMessage: null,
        errors: const [],
      );
      return;
    }
    state = state.copyWith(
      phase: LearningSessionPhase.finished,
      clearCurrentItem: true,
      clearWord: true,
      clearCard: true,
      clearQuestion: true,
      clearLastAnswer: true,
      error: null,
      errorMessage: null,
      errors: const [],
    );
  }

  /// Shows the next practice-round question, avoiding consecutive same words
  /// whenever more than one candidate exists.
  Future<void> _showPracticeQuestion(List<DailyStudyItemView> practice) async {
    _practiceRound = _practiceRound
        .where((key) => practice.any((view) => view.wordKey == key))
        .toList();
    final hasMultipleCandidates = practice.length > 1;
    final roundHasAlternative = _practiceRound.any(
      (key) => key != _lastPracticeWordKey,
    );

    // Rebuild when the round is empty or when an interruption left only the
    // previously asked word in an otherwise multi-word candidate set.
    if (_practiceRound.isEmpty ||
        (hasMultipleCandidates && !roundHasAlternative)) {
      _practiceRound = _scheduler.shuffled(
        practice.map((view) => view.wordKey).toList(),
      );
    }

    var nextIndex = 0;
    if (hasMultipleCandidates && _practiceRound.first == _lastPracticeWordKey) {
      final alternative = _practiceRound.indexWhere(
        (key) => key != _lastPracticeWordKey,
      );
      if (alternative >= 0) {
        nextIndex = alternative;
      }
    }
    final key = _practiceRound.removeAt(nextIndex);
    final view = practice.firstWhere((candidate) => candidate.wordKey == key);
    _lastPracticeWordKey = key;
    await _showLearningPractice(view);
  }

  Future<void> _showLearningPractice(DailyStudyItemView view) async {
    final item = view.item;
    final passed = await _study.passedQuestionKeys(
      planId: item.planId,
      localDate: item.localDate,
      canonicalWordKey: view.wordKey,
    );
    final meaningChoice = item.learningCorrectCount > 0
        ? _englishMeaningChoiceFor(view.word)
        : null;
    _showLearningQuestion(
      view,
      meaningChoice != null && !passed.contains(meaningChoice.id)
          ? meaningChoice
          : _scheduler.pickLearningPractice(
              view.word,
              includeDictation: item.learningDictationPassedAt == null,
              passedQuestionKeys: passed,
            ),
    );
  }

  EnglishMeaningChoice? _englishMeaningChoiceFor(CanonicalWord word) =>
      _englishMeaningChoices.putIfAbsent(
        word.key,
        () => EnglishMeaningChoice.forWord(
          word,
          state.today!.items.map((view) => view.word),
        ),
      );

  Iterable<LearningQuestion> _reviewQuestionsFor(CanonicalWord word) sync* {
    yield* filterStudyQuestions(word).questions;
    final meaningChoice = _englishMeaningChoiceFor(word);
    if (meaningChoice != null) yield meaningChoice;
  }

  /// Fixes missing/invalid review slots, then opens the reinforcement queue.
  Future<void> _beginReinforcement({
    required LearningPlan plan,
    required StudyDay today,
  }) async {
    final now = _clock.nowUtc();
    for (final view in _pending(_reinforcementItems(today))) {
      var item = view.item;
      final availableKeys = _reviewQuestionsFor(view.word)
          .map((question) => question.id)
          .toSet();
      for (final slot in ReviewQuestionSlot.values) {
        // A passed slot is immutable even when its source question disappeared
        // from the current content snapshot.
        if (item.reviewPassedAt(slot) != null) {
          continue;
        }
        final key = item.reviewQuestionKey(slot);
        if (key != null && availableKeys.contains(key)) {
          continue;
        }
        final pair = _scheduler.pickReviewQuestions(view.word);
        final question = slot == ReviewQuestionSlot.dictation
            ? pair.dictation
            : (_englishMeaningChoiceFor(view.word) ?? pair.other);
        if (question.id == key) {
          continue;
        }
        item = await _study.saveReviewQuestion(
          planId: plan.id,
          localDate: today.localDate,
          canonicalWordKey: view.wordKey,
          slot: slot,
          canonicalQuestionKey: question.id,
          meaningChoice: question is EnglishMeaningChoice ? question : null,
          replace: true,
          selectedAt: now,
        );
        _replaceTodayItem(item);
      }
    }

    final currentToday = state.today!;
    _reviewQueue = _buildReviewQueue(currentToday);
    state = state.copyWith(
      stage: LearningSessionStage.reinforcement,
      phaseCompletedCount: _phaseCompletedCount(
        currentToday,
        LearningSessionStage.reinforcement,
      ),
      phaseTotalCount: _reinforcementItems(currentToday).length,
    );
    _showNextReviewEntry(plan: plan, today: currentToday);
  }

  /// All unpassed `(wordKey, slot, questionKey)` pairs of the persisted day,
  /// shuffled and reordered to avoid consecutive same words.
  List<_ReviewEntry> _buildReviewQueue(StudyDay today) {
    final entries = <_ReviewEntry>[];
    for (final view in _reinforcementItems(today)) {
      final item = view.item;
      if (item.status != DailyItemStatus.pending) {
        continue;
      }
      final questionKeys = _reviewQuestionsFor(view.word)
          .map((question) => question.id)
          .toSet();
      for (final slot in ReviewQuestionSlot.values) {
        final key = item.reviewQuestionKey(slot);
        if (key == null ||
            item.reviewPassedAt(slot) != null ||
            !questionKeys.contains(key)) {
          continue;
        }
        entries.add(
          _ReviewEntry(wordKey: view.wordKey, slot: slot, questionKey: key),
        );
      }
    }
    if (entries.isEmpty) {
      return const [];
    }
    return _avoidConsecutiveSameWord(_scheduler.shuffled(entries));
  }

  List<_ReviewEntry> _avoidConsecutiveSameWord(List<_ReviewEntry> entries) {
    final ordered = List<_ReviewEntry>.of(entries);
    for (var index = 1; index < ordered.length; index++) {
      if (ordered[index].wordKey != ordered[index - 1].wordKey) {
        continue;
      }
      var swapped = false;
      for (var swap = index + 1; swap < ordered.length; swap++) {
        if (ordered[swap].wordKey != ordered[index].wordKey) {
          final temp = ordered[index];
          ordered[index] = ordered[swap];
          ordered[swap] = temp;
          swapped = true;
          break;
        }
      }
      if (!swapped) {
        break;
      }
    }
    return ordered;
  }

  /// Shows the next still-valid review entry, rebuilding the queue from
  /// persisted state when the in-memory queue ran out.
  void _showNextReviewEntry({
    required LearningPlan plan,
    required StudyDay today,
  }) {
    _reviewQueue = _reviewQueue.where(_entryStillPending).toList();
    if (_reviewQueue.isEmpty) {
      _reviewQueue = _buildReviewQueue(state.today!);
    }
    if (_reviewQueue.isEmpty) {
      state = state.copyWith(
        phase: LearningSessionPhase.finished,
        clearCurrentItem: true,
        clearWord: true,
        clearCard: true,
        clearQuestion: true,
        clearLastAnswer: true,
        error: null,
        errorMessage: null,
        errors: const [],
      );
      return;
    }
    final entry = _reviewQueue.removeAt(0);
    final view = _reinforcementItems(state.today!)
        .firstWhere((candidate) => candidate.wordKey == entry.wordKey);
    final question = _reviewQuestionsFor(view.word)
        .firstWhere((candidate) => candidate.id == entry.questionKey);
    final keepAttempt =
        state.currentItem?.wordKey == view.wordKey &&
        state.question?.id == question.id;
    state = LearningSessionState(
      phase: LearningSessionPhase.answering,
      stage: LearningSessionStage.reinforcement,
      plan: plan,
      today: state.today,
      currentItem: view,
      word: view.word,
      card: view.card,
      question: question,
      itemIndex: state.completedCount,
      itemCount: state.today!.items.length,
      completedCount: state.completedCount,
      totalCount: state.today!.items.length,
      phaseCompletedCount: _phaseCompletedCount(
        state.today!,
        LearningSessionStage.reinforcement,
      ),
      phaseTotalCount: _reinforcementItems(state.today!).length,
      learningCorrectCount: 0,
      currentReviewSlot: entry.slot,
      lastAnswer: keepAttempt ? state.lastAnswer : null,
      pronunciationAppearanceId: ++_appearanceSerial,
    );
  }

  bool _entryStillPending(_ReviewEntry entry) {
    final view = _reviewViewFor(entry.wordKey);
    if (view == null || view.item.status != DailyItemStatus.pending) {
      return false;
    }
    if (view.item.reviewPassedAt(entry.slot) != null) {
      return false;
    }
    return _reviewQuestionsFor(view.word)
        .any((question) => question.id == entry.questionKey);
  }

  void _showLearningCard(DailyStudyItemView view) {
    final today = state.today!;
    state = LearningSessionState(
      phase: LearningSessionPhase.showingWord,
      stage: state.stage,
      plan: state.plan,
      today: today,
      currentItem: view,
      word: view.word,
      card: view.card,
      itemIndex: today.completedCount,
      itemCount: today.items.length,
      completedCount: today.completedCount,
      totalCount: today.items.length,
      phaseCompletedCount: _phaseCompletedCount(today, state.stage),
      phaseTotalCount: _phaseTotalCount(today, state.stage),
      learningCorrectCount: view.item.learningCorrectCount,
      lastAnswer: null,
      pronunciationAppearanceId: ++_appearanceSerial,
    );
  }

  void _showLearningQuestion(
    DailyStudyItemView view,
    LearningQuestion question,
  ) {
    final today = state.today!;
    final keepAttempt =
        state.currentItem?.wordKey == view.wordKey &&
        state.question?.id == question.id;
    state = LearningSessionState(
      phase: LearningSessionPhase.answering,
      stage: state.stage,
      plan: state.plan,
      today: today,
      currentItem: view,
      word: view.word,
      card: view.card,
      question: question,
      itemIndex: today.completedCount,
      itemCount: today.items.length,
      completedCount: today.completedCount,
      totalCount: today.items.length,
      phaseCompletedCount: _phaseCompletedCount(today, state.stage),
      phaseTotalCount: _phaseTotalCount(today, state.stage),
      learningCorrectCount: view.item.learningCorrectCount,
      lastAnswer: keepAttempt ? state.lastAnswer : null,
      pronunciationAppearanceId: ++_appearanceSerial,
    );
  }

  LearningSessionState _baseState({
    required LearningPlan plan,
    required StudyDay today,
    required LearningSessionStage stage,
    required LearningSessionPhase phase,
  }) {
    return LearningSessionState(
      phase: phase,
      stage: stage,
      plan: plan,
      today: today,
      itemIndex: today.completedCount,
      itemCount: today.items.length,
      completedCount: today.completedCount,
      totalCount: today.items.length,
      phaseCompletedCount: _phaseCompletedCount(today, stage),
      phaseTotalCount: _phaseTotalCount(today, stage),
    );
  }

  /// Replaces the persisted [DailyItem] inside the frozen day and refreshes
  /// every counter derived from it.
  void _replaceTodayItem(DailyItem updated) {
    final today = state.today;
    if (today == null) {
      return;
    }
    DailyStudyItemView? replacement(DailyStudyItemView view) {
      if (view.wordKey != updated.canonicalWordKey) {
        return null;
      }
      return DailyStudyItemView(
        item: updated,
        word: view.word,
        card: view.card,
      );
    }

    final newItems = [
      for (final view in today.newItems) replacement(view) ?? view,
    ];
    final reviewItems = [
      for (final view in today.reviewItems) replacement(view) ?? view,
    ];
    final nextDay = StudyDay(
      planId: today.planId,
      localDate: today.localDate,
      newItems: newItems,
      reviewItems: reviewItems,
    );
    final currentItem = state.currentItem;
    DailyStudyItemView? nextCurrent;
    if (currentItem != null &&
        currentItem.wordKey == updated.canonicalWordKey) {
      nextCurrent = _firstWhere([
        ...newItems,
        ...reviewItems,
      ], (view) => view.wordKey == updated.canonicalWordKey);
    }
    state = state.copyWith(
      today: nextDay,
      currentItem: nextCurrent,
      itemIndex: nextDay.completedCount,
      itemCount: nextDay.items.length,
      completedCount: nextDay.completedCount,
      totalCount: nextDay.items.length,
      phaseCompletedCount: _phaseCompletedCount(nextDay, state.stage),
      phaseTotalCount: _phaseTotalCount(nextDay, state.stage),
      learningCorrectCount:
          nextCurrent != null && state.stage == LearningSessionStage.learning
          ? nextCurrent.item.learningCorrectCount
          : state.learningCorrectCount,
    );
  }

  bool _sameDaySnapshot(StudyDay? current, StudyDay? persisted) {
    if (current == null || persisted == null) {
      return current == persisted;
    }
    if (current.planId != persisted.planId ||
        current.localDate != persisted.localDate ||
        current.newItems.length != persisted.newItems.length ||
        current.reviewItems.length != persisted.reviewItems.length) {
      return false;
    }
    final currentItems = {for (final view in current.items) view.wordKey: view};
    for (final persistedView in persisted.items) {
      final currentView = currentItems[persistedView.wordKey];
      final currentItem = currentView?.item;
      if (currentView == null ||
          currentItem == null ||
          currentItem.itemType != persistedView.item.itemType ||
          currentItem.status != persistedView.item.status ||
          currentItem.learningStage != persistedView.item.learningStage ||
          currentItem.learningCorrectCount !=
              persistedView.item.learningCorrectCount ||
          currentItem.learningWrongStreak !=
              persistedView.item.learningWrongStreak ||
          currentItem.learningRelearnCount !=
              persistedView.item.learningRelearnCount ||
          currentItem.learningDictationPassedAt !=
              persistedView.item.learningDictationPassedAt ||
          currentItem.reviewDictationQuestionKey !=
              persistedView.item.reviewDictationQuestionKey ||
          currentItem.reviewOtherQuestionKey !=
              persistedView.item.reviewOtherQuestionKey ||
          currentItem.reviewDictationPassedAt !=
              persistedView.item.reviewDictationPassedAt ||
          currentItem.reviewOtherPassedAt !=
              persistedView.item.reviewOtherPassedAt ||
          currentItem.reviewWrongCount != persistedView.item.reviewWrongCount ||
          _wordContentFingerprint(currentView.word) !=
              _wordContentFingerprint(persistedView.word) ||
          _cardContentFingerprint(currentView.card) !=
              _cardContentFingerprint(persistedView.card)) {
        return false;
      }
    }
    return currentItems.length == persisted.items.length;
  }

  Object _wordContentFingerprint(CanonicalWord word) {
    return Object.hash(
      word.key,
      word.languageCode,
      word.headword,
      word.reading,
      word.partOfSpeech,
      word.senseKey,
      Object.hashAll(word.definitions),
      Object.hashAll(
        word.examples.map(
          (example) => Object.hash(example.text, example.translation),
        ),
      ),
      Object.hashAll(
        word.forms.map((form) => Object.hash(form.key, form.text, form.label)),
      ),
      Object.hashAll(word.questions.map(_questionContentFingerprint)),
      Object.hashAll(
        word.sources.map(
          (source) => Object.hash(
            source.packId,
            source.languageCode,
            _learningWordContentFingerprint(source.word),
          ),
        ),
      ),
    );
  }

  Object _learningWordContentFingerprint(LearningWord word) {
    return Object.hash(
      word.id,
      word.headword,
      word.reading,
      word.partOfSpeech,
      word.senseKey,
      Object.hashAll(word.definitions),
      Object.hashAll(
        word.examples.map(
          (example) => Object.hash(example.text, example.translation),
        ),
      ),
      Object.hashAll(
        word.forms.map((form) => Object.hash(form.key, form.text, form.label)),
      ),
      Object.hashAll(word.questions.map(_questionContentFingerprint)),
    );
  }

  Object _questionContentFingerprint(LearningQuestion question) {
    return Object.hash(
      question.id,
      question.wordId,
      question.type,
      question.formKey,
      question.stem,
      Object.hashAll(question.options),
      Object.hashAll(question.optionWords),
      Object.hashAll(question.answers),
      question.explanation,
      question.caseSensitive,
    );
  }

  Object _cardContentFingerprint(LearningCard card) {
    return Object.hash(
      card.cardId,
      card.cardKey,
      card.planId,
      card.wordId,
      card.stability,
      card.difficulty,
      card.due,
      card.lastReview,
      card.elapsedDays,
      card.scheduledDays,
      card.reps,
      card.lapses,
      card.state,
      card.learningStepIndex,
      card.createdAt,
      card.updatedAt,
    );
  }

  DailyStudyItemView? _viewFor(String wordKey) {
    final today = state.today;
    if (today == null) {
      return null;
    }
    return _firstWhere(today.items, (view) => view.wordKey == wordKey);
  }

  DailyStudyItemView? _reviewViewFor(String wordKey) {
    final today = state.today;
    if (today == null) {
      return null;
    }
    return _firstWhere(
      _reinforcementItems(today),
      (view) => view.wordKey == wordKey,
    );
  }

  /// Due review views, excluding any key that also appears in today's new list.
  List<DailyStudyItemView> _reinforcementItems(StudyDay today) {
    final newWordKeys = today.newItems.map((view) => view.wordKey).toSet();
    return today.reviewItems
        .where((view) => !newWordKeys.contains(view.wordKey))
        .toList(growable: false);
  }

  List<DailyStudyItemView> _pending(Iterable<DailyStudyItemView> items) {
    return items
        .where((view) => view.item.status == DailyItemStatus.pending)
        .toList();
  }

  int _phaseCompletedCount(StudyDay today, LearningSessionStage stage) {
    final items = stage == LearningSessionStage.learning
        ? today.newItems
        : _reinforcementItems(today);
    return items
        .where((view) => view.item.status == DailyItemStatus.done)
        .length;
  }

  int _phaseTotalCount(StudyDay today, LearningSessionStage stage) {
    return stage == LearningSessionStage.learning
        ? today.newItems.length
        : _reinforcementItems(today).length;
  }

  T? _firstWhere<T>(Iterable<T> values, bool Function(T) test) {
    for (final value in values) {
      if (test(value)) {
        return value;
      }
    }
    return null;
  }

  bool _samePlanContext(LearningPlan left, LearningPlan right) {
    if (left.id != right.id ||
        normalizeLanguageCode(left.languageCode) !=
            normalizeLanguageCode(right.languageCode) ||
        left.dailyNewCount != right.dailyNewCount) {
      return false;
    }
    final leftMaterialIds = left.materialIds.toSet().toList()..sort();
    final rightMaterialIds = right.materialIds.toSet().toList()..sort();
    if (leftMaterialIds.length != rightMaterialIds.length) {
      return false;
    }
    for (var index = 0; index < leftMaterialIds.length; index++) {
      if (leftMaterialIds[index] != rightMaterialIds[index]) {
        return false;
      }
    }
    return true;
  }

  Future<bool> _isWriteContextCurrent({
    required LearningPlan plan,
    required StudyDay today,
  }) async {
    if (!await _library.isCurrentPlanContext(plan)) {
      return false;
    }
    return _clock.localDate(_clock.nowUtc()) == today.localDate;
  }

  void _resetQueues() {
    _englishMeaningChoices.clear();
    _reviewQueue = const [];
    _practiceRound = const [];
    // _lastPracticeWordKey intentionally survives a same-context start() so
    // resuming an active round cannot repeat the question just shown.
    _postInitialWordKey = null;
  }

  void _fail(Object error) {
    final errors = error is LearningFormatException
        ? error.errors
        : [LearningValidationError(path: r'$', message: error.toString())];
    state = state.copyWith(
      phase: LearningSessionPhase.error,
      error: error,
      errorMessage: errors.map((entry) => entry.toString()).join('\n'),
      errors: errors,
    );
  }
}
