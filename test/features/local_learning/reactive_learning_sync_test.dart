import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/word_pronouncer.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_session_screen.dart';

import '../../support/harness.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);

LearningQuestion _choice(String wordId, String headword) {
  return LearningQuestion(
    id: '$wordId.choice',
    wordId: wordId,
    type: LearningQuestionType.choice,
    stem: 'Choose $headword.',
    options: const ['学习', '旅行'],
    answers: const ['学习'],
    explanation: 'Study means 学习.',
  );
}

LearningQuestion _dictation(String wordId, String headword) {
  return LearningQuestion(
    id: '$wordId.dictation',
    wordId: wordId,
    type: LearningQuestionType.dictation,
    stem: 'Listen and write.',
    answers: [headword],
    formKey: 'base',
  );
}

LearningQuestion _fill(String wordId, String headword) {
  return LearningQuestion(
    id: '$wordId.fill',
    wordId: wordId,
    type: LearningQuestionType.fillBlank,
    stem: 'I ___ $headword.',
    answers: [headword],
    formKey: 'base',
  );
}

LearningWord _learningWord(String wordId, String headword) {
  return LearningWord(
    id: wordId,
    headword: headword,
    senseKey: 'definition',
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: const ['释义'],
    questions: [
      _choice(wordId, headword),
      _dictation(wordId, headword),
      _fill(wordId, headword),
    ],
  );
}

LearningPack _pack({
  required String packId,
  required String wordId,
  required String headword,
  bool includeSecondWord = false,
}) {
  return LearningPack(
    id: packId,
    version: 1,
    title: packId,
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [
      _learningWord(wordId, headword),
      if (includeSecondWord) _learningWord('sync.travel', 'travel'),
    ],
  );
}

Future<void> _seedPlan(
  AppDatabase database, {
  required String packId,
  required String wordId,
  required String headword,
  LearningClock clock = const _FixedLearningClock(),
}) async {
  final library = LearningLibraryRepository(database, clock: clock);
  final preview = await library.previewContentImport(
    LearningContentFile(
      packs: [_pack(packId: packId, wordId: wordId, headword: headword)],
    ),
  );
  await library.applyContentImport(ContentImportPlan.fromPreview(preview));
  await library.savePlan(
    materialIds: [packId],
    languageCode: 'en',
    dailyNewCount: 10,
  );
}

Future<void> _waitFor(bool Function() condition, String description) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    if (condition()) return;
    await pumpEventQueue(times: 1);
  }
  fail('Timed out waiting for $description.');
}

int _correctOptionIndex(LearningQuestion question) {
  return question.options.indexOf(question.answers.first);
}

class _FixedLearningClock extends LearningClock {
  const _FixedLearningClock();

  @override
  Duration get localOffset => Duration.zero;

  @override
  DateTime nowUtc() => _now;
}

class _NoopPronouncer implements WordPronouncer {
  @override
  Future<void> stop() async {}

  @override
  Future<void> prefetch(String text, {String? languageCode}) async {}

  @override
  Future<WordPronunciationResult> speak(
    String text, {
    String? languageCode,
  }) async {
    return const WordPronunciationResult(
      status: WordPronunciationStatus.played,
    );
  }

  @override
  Future<WordPronunciationResult> regenerate(
    String text, {
    String? languageCode,
  }) async {
    return const WordPronunciationResult(
      status: WordPronunciationStatus.played,
    );
  }
}

class _CountingLibrary extends LearningLibraryRepository {
  _CountingLibrary(super.database, {super.clock});

  int matchingWordsIncludingMasteredCalls = 0;

  void resetCalls() {
    matchingWordsIncludingMasteredCalls = 0;
  }

  @override
  Future<List<CanonicalWord>> matchingWordsIncludingMastered(
    LearningPlan plan,
  ) {
    matchingWordsIncludingMasteredCalls++;
    return super.matchingWordsIncludingMastered(plan);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('learning writes reach home and detail without manual invalidation', () async {
    final bus = AppDataChangeBus();
    addTearDown(bus.dispose);
    final database = AppDatabase.forTesting(NativeDatabase.memory(), bus: bus);
    addTearDown(database.close);
    const clock = _FixedLearningClock();
    await _seedPlan(
      database,
      packId: 'sync.pack',
      wordId: 'sync.word',
      headword: 'study',
      clock: clock,
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        appDataChangeBusProvider.overrideWithValue(bus),
        learningClockProvider.overrideWithValue(clock),
        learningBootstrapProvider.overrideWith((ref) async {}),
      ],
    );
    addTearDown(container.dispose);

    final homeEvents = <LearningHomeData?>[];
    final homeSubscription = container.listen(learningHomeProvider, (_, next) {
      if (next.hasValue) homeEvents.add(next.value);
    }, fireImmediately: true);
    addTearDown(homeSubscription.close);
    await _waitFor(() => homeEvents.isNotEmpty, 'initial home snapshot');
    final initialHome = homeEvents.last!;
    final wordKey = initialHome.today.newItems.single.wordKey;
    final detailEvents = <LearningWordDetailData?>[];
    final detailSubscription = container.listen(
      learningWordDetailProvider((initialHome.plan.id, wordKey)),
      (_, next) {
        if (next.hasValue) detailEvents.add(next.value);
      },
      fireImmediately: true,
    );
    addTearDown(detailSubscription.close);
    await _waitFor(() => detailEvents.isNotEmpty, 'initial word detail');
    expect(initialHome.overview.learnedCount, 0);
    expect(detailEvents.last!.history, isEmpty);

    bus.resetForTesting();
    final controller = container.read(learningSessionProvider.notifier);
    await controller.start();
    await controller.remember();
    for (var step = 0; step < 20; step++) {
      final state = container.read(learningSessionProvider);
      if (state.phase == LearningSessionPhase.finished) break;
      if (state.phase == LearningSessionPhase.showingWord) {
        await controller.remember();
        continue;
      }
      final question = state.currentQuestion!;
      if (question.type == LearningQuestionType.choice) {
        await controller.answer(optionIndex: _correctOptionIndex(question));
      } else {
        await controller.answer(text: question.answers.first);
      }
    }
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.finished,
    );

    await _waitFor(
      () => homeEvents.length > 1 && homeEvents.last!.overview.learnedCount > 0,
      'reactive home progress (events=${homeEvents.length}, learned=${homeEvents.last?.overview.learnedCount}, session=${container.read(learningSessionProvider).phase})',
    );
    await _waitFor(
      () => detailEvents.length > 1 && detailEvents.last!.history.isNotEmpty,
      'reactive detail history',
    );

    expect(
      bus.value,
      0,
      reason: 'learning writes must not use AppDataChangeBus',
    );
    expect(homeEvents.last!.overview.learnedCount, 1);
    expect(detailEvents.last!.history, isNotEmpty);
  });

  test('one answer does not reload the full plan word scope', () async {
    final bus = AppDataChangeBus();
    addTearDown(bus.dispose);
    final database = AppDatabase.forTesting(NativeDatabase.memory(), bus: bus);
    addTearDown(database.close);
    const clock = _FixedLearningClock();
    await _seedPlan(
      database,
      packId: 'guard.pack',
      wordId: 'guard.word',
      headword: 'study',
      clock: clock,
    );
    final counting = _CountingLibrary(database, clock: clock);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        appDataChangeBusProvider.overrideWithValue(bus),
        learningClockProvider.overrideWithValue(clock),
        learningBootstrapProvider.overrideWith((ref) async {}),
        libraryRepositoryProvider.overrideWithValue(counting),
      ],
    );
    addTearDown(container.dispose);

    final homeEvents = <LearningHomeData?>[];
    final homeSubscription = container.listen(learningHomeProvider, (_, next) {
      if (next.hasValue) homeEvents.add(next.value);
    }, fireImmediately: true);
    addTearDown(homeSubscription.close);
    await _waitFor(() => homeEvents.isNotEmpty, 'initial home snapshot');

    final initialHome = homeEvents.last!;
    final overviewEvents = <LearningOverview>[];
    final overviewSubscription = container.listen(
      learningOverviewProvider(initialHome.plan),
      (_, next) {
        if (next.hasValue) overviewEvents.add(next.value!);
      },
      fireImmediately: true,
    );
    addTearDown(overviewSubscription.close);
    final dayKey = LearningPreparationKey.fromPlan(
      initialHome.plan,
      clock,
      clock.nowUtc(),
    );
    final dayEvents = <StudyDay?>[];
    final daySubscription = container.listen(learningStudyDayProvider(dayKey), (
      _,
      next,
    ) {
      if (next.hasValue) dayEvents.add(next.value);
    }, fireImmediately: true);
    addTearDown(daySubscription.close);
    await _waitFor(() => dayEvents.isNotEmpty, 'initial day snapshot');
    counting.resetCalls();

    final controller = container.read(learningSessionProvider.notifier);
    await controller.start();
    if (container.read(learningSessionProvider).phase ==
        LearningSessionPhase.showingWord) {
      await controller.remember();
    }
    final question = container.read(learningSessionProvider).currentQuestion!;
    if (question.type == LearningQuestionType.choice) {
      await controller.answer(optionIndex: _correctOptionIndex(question));
    } else {
      await controller.answer(text: question.answers.first);
    }
    await _waitFor(
      () => dayEvents.length > 1,
      'day snapshot after one answer (events=${dayEvents.length})',
    );
    await _waitFor(
      () => overviewEvents.length > 1,
      'progress snapshot after one answer (events=${overviewEvents.length})',
    );
    expect(
      homeEvents.length,
      greaterThan(1),
      reason: 'home must re-emit from the reactive snapshots',
    );
    expect(
      counting.matchingWordsIncludingMasteredCalls,
      0,
      reason: 'one answer must not reload the full plan word scope',
    );
  });

  test(
    'plan scope reacts to imported content without manual invalidation',
    () async {
      final bus = AppDataChangeBus();
      addTearDown(bus.dispose);
      final database = AppDatabase.forTesting(
        NativeDatabase.memory(),
        bus: bus,
      );
      addTearDown(database.close);
      const clock = _FixedLearningClock();
      await _seedPlan(
        database,
        packId: 'sync.pack',
        wordId: 'sync.word',
        headword: 'study',
        clock: clock,
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          appDataChangeBusProvider.overrideWithValue(bus),
          learningClockProvider.overrideWithValue(clock),
        ],
      );
      addTearDown(container.dispose);

      final library = container.read(libraryRepositoryProvider);
      final plan = (await library.currentPlan())!;
      final scopeEvents = <LearningOverview>[];
      final subscription = container.listen(learningPlanScopeProvider(plan), (
        _,
        next,
      ) {
        if (next.hasValue) scopeEvents.add(next.value!);
      }, fireImmediately: true);
      addTearDown(subscription.close);
      await _waitFor(() => scopeEvents.isNotEmpty, 'initial plan scope');
      expect(scopeEvents.last.totalCount, 1);
      bus.resetForTesting();

      final replacement = _pack(
        packId: 'sync.pack',
        wordId: 'sync.word',
        headword: 'study',
        includeSecondWord: true,
      );
      final preview = await library.previewContentImport(
        LearningContentFile(packs: [replacement]),
      );
      await library.applyContentImport(
        ContentImportPlan.fromPreview(
          preview,
          choices: const {'sync.pack': PackConflictChoice.replace},
        ),
      );

      await _waitFor(
        () => scopeEvents.last.totalCount == 2,
        'plan scope content refresh',
      );
      expect(bus.value, 0);
    },
  );

  testWidgets('database replacement rebuilds the session screen state', (
    tester,
  ) async {
    useTallSurface(tester);
    final firstDatabase = AppDatabase.forTesting(NativeDatabase.memory());
    final replacementDatabase = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(firstDatabase.close);
    addTearDown(replacementDatabase.close);
    await _seedPlan(
      firstDatabase,
      packId: 'first.pack',
      wordId: 'first.word',
      headword: 'first',
    );
    await _seedPlan(
      replacementDatabase,
      packId: 'replacement.pack',
      wordId: 'replacement.word',
      headword: 'replacement',
    );

    final activeDatabase = StateProvider<AppDatabase>((ref) => firstDatabase);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWith((ref) => ref.watch(activeDatabase)),
        learningClockProvider.overrideWithValue(const _FixedLearningClock()),
        wordPronouncerProvider.overrideWithValue(_NoopPronouncer()),
        learningBootstrapProvider.overrideWith((ref) async {}),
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
    expect(find.text('first'), findsOneWidget);
    expect(container.read(learningSessionProvider).today, isNotNull);

    container.read(activeDatabase.notifier).state = replacementDatabase;
    container.invalidate(appDatabaseProvider);
    for (var attempt = 0; attempt < 40; attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('replacement').evaluate().isNotEmpty) break;
    }

    expect(
      identical(container.read(appDatabaseProvider), replacementDatabase),
      isTrue,
    );
    expect(find.text('replacement'), findsOneWidget);
    expect(find.text('first'), findsNothing);
    final session = container.read(learningSessionProvider);
    expect(session.today, isNotNull);
    expect(session.today!.newItems.single.word.headword, 'replacement');
  });
}
