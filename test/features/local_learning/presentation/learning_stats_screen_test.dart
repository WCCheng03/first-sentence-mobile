import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/backup_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/word_history.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_stats_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_word_detail_screen.dart';

import '../../../support/harness.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);
const _planId = 'plan.stats';
const _packId = 'pack.stats';

LearningWord _word(String id, String headword) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: '$headword-sense',
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: ['$headword 的释义'],
    questions: [
      LearningQuestion(
        id: '$id.question',
        wordId: id,
        type: LearningQuestionType.choice,
        stem: 'Choose $headword.',
        options: [headword, 'other'],
        answers: [headword],
      ),
    ],
  );
}

CanonicalWord _canonicalWord(LearningWord word) {
  return buildCanonicalWords([
    SourceWord(packId: _packId, languageCode: 'en', word: word),
  ]).single;
}

LearningPack _pack() {
  return LearningPack(
    id: _packId,
    version: 1,
    title: '统计词集',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [
      _word('word.one', 'study'),
      _word('word.two', 'travel'),
      _word('word.three', 'sing'),
    ],
  );
}

LearningCard _card(
  String wordId, {
  required DateTime due,
  required int scheduledDays,
  required LearningCardState state,
}) {
  return LearningCard(
    cardId: wordId.hashCode,
    cardKey: cardKeyFor(_planId, wordId),
    planId: _planId,
    wordId: wordId,
    stability: 12,
    difficulty: 5,
    due: due,
    lastReview: _now,
    elapsedDays: 1,
    scheduledDays: scheduledDays,
    reps: 3,
    lapses: 0,
    state: state,
    createdAt: _now.subtract(const Duration(days: 10)),
    updatedAt: _now,
  );
}

LearningStatsData _statsData() {
  final plan = LearningPlan(
    id: _planId,
    languageCode: 'en',
    dailyNewCount: 10,
    createdAt: _now.subtract(const Duration(days: 10)),
    updatedAt: _now,
  );
  final pack = _pack();
  final words = pack.words.map(_canonicalWord).toList(growable: false);
  final mastered = _card(
    words[0].key,
    due: _now.add(const Duration(days: 30)),
    scheduledDays: 30,
    state: LearningCardState.review,
  );
  final due = _card(
    words[1].key,
    due: _now.subtract(const Duration(days: 1)),
    scheduledDays: 2,
    state: LearningCardState.review,
  );
  return LearningStatsData(
    plan: plan,
    overview: const LearningOverview(
      totalCount: 3,
      learnedCount: 2,
      masteredCount: 1,
      dueCount: 1,
      completedDayCount: 2,
    ),
    words: [
      LearningWordProgressData(word: words[0], card: mastered),
      LearningWordProgressData(word: words[1], card: due),
      LearningWordProgressData(word: words[2], card: null),
    ],
  );
}

ReviewEvent _event(String id, DateTime reviewedAt, LearningRating rating) {
  return ReviewEvent(
    id: id,
    planId: _planId,
    canonicalWordKey: _canonicalWord(_word('word.one', 'study')).key,
    rating: rating,
    reviewedAt: reviewedAt,
    algorithmVersion: 'fsrs-2.0.1',
    elapsedDays: 0,
    scheduledDays: 1,
    stability: 1,
    difficulty: 4,
    cardPhase: LearningCardState.learning,
    reps: 1,
    lapses: 0,
    totalReviews: 1,
  );
}

LearningWordDetailData _wordDetail() {
  final pack = _pack();
  final word = _canonicalWord(pack.words.first);
  return LearningWordDetailData(
    planId: _planId,
    word: word,
    card: _card(
      word.key,
      due: _now.add(const Duration(days: 30)),
      scheduledDays: 30,
      state: LearningCardState.review,
    ),
    history: [
      ReviewHistoryEntry(
        _event(
          'event.old',
          _now.subtract(const Duration(days: 2)),
          LearningRating.again,
        ),
      ),
      AttemptHistoryEntry(
        LearningAttempt(
          id: 'attempt.middle',
          planId: _planId,
          canonicalWordKey: word.key,
          canonicalQuestionKey: word.questions.single.id,
          answeredAt: _now.subtract(const Duration(hours: 1)),
          answer: const {'optionIndex': 0},
          correct: true,
        ),
      ),
      ReviewHistoryEntry(_event('event.new', _now, LearningRating.good)),
    ],
  );
}

Widget _statsScreen(
  LearningStatsData? data, {
  VoidCallback? onWordTap,
  double textScale = 1,
}) {
  return ProviderScope(
    overrides: [
      learningStatsProvider.overrideWith((ref) => Stream.value(data)),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: LearningStatsScreen(onWordTap: onWordTap),
    ),
  );
}

Widget _wordDetailScreen(LearningWordDetailData data) {
  return ProviderScope(
    overrides: [
      learningWordDetailProvider((_planId, data.word.key))
          .overrideWith((ref) => Stream.value(data)),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: LearningWordDetailScreen(planId: _planId, wordId: data.word.key),
    ),
  );
}

void main() {
  testWidgets('empty stats has a local empty state and no server error', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(_statsScreen(null));
    await tester.pumpAndSettle();

    expect(find.text('还没有学习计划'), findsOneWidget);
    expect(find.textContaining('服务响应'), findsNothing);
    expect(find.textContaining('requestId'), findsNothing);
  });

  testWidgets('stats retains previous data after a transient stream error', (
    tester,
  ) async {
    useTallSurface(tester);
    final controller = StreamController<LearningStatsData?>();
    addTearDown(controller.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningStatsProvider.overrideWith((ref) => controller.stream),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const LearningStatsScreen(),
        ),
      ),
    );

    controller.add(_statsData());
    await tester.pumpAndSettle();
    expect(find.text('study'), findsWidgets);

    controller.addError(StateError('transient read failure'));
    await tester.pumpAndSettle();

    expect(find.text('study'), findsWidgets);
    expect(find.textContaining('transient read failure'), findsNothing);

    controller.add(_statsData());
    await tester.pumpAndSettle();
    expect(find.text('study'), findsWidgets);
  });

  testWidgets('stats shows local overview and word progress', (tester) async {
    useTallSurface(tester);
    final data = _statsData();
    await tester.pumpWidget(_statsScreen(data));
    await tester.pumpAndSettle();

    expect(find.text('学习统计'), findsOneWidget);
    expect(find.text('3'), findsWidgets);
    expect(find.text('study'), findsWidgets);
    expect(find.text('travel'), findsWidgets);
    expect(
      find.byKey(Key('word-progress-${data.words[0].word.key}')),
      findsOneWidget,
    );
    expect(
      find.byKey(Key('word-progress-${data.words[1].word.key}')),
      findsOneWidget,
    );
  });

  testWidgets('stats filters stay visible at 200 percent text', (tester) async {
    useTallSurface(tester, size: const Size(412, 2600));
    await tester.pumpWidget(_statsScreen(_statsData(), textScale: 2));
    await tester.pumpAndSettle();

    final chips = find.byType(ChoiceChip);
    expect(chips, findsNWidgets(4));
    final viewportWidth =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    for (var index = 0; index < 4; index++) {
      final rect = tester.getRect(chips.at(index));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(viewportWidth));
    }
  });

  testWidgets('word detail shows local history newest first', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(_wordDetailScreen(_wordDetail()));
    await tester.pumpAndSettle();

    expect(find.text('study'), findsWidgets);
    expect(find.text('学习历史'), findsOneWidget);
    expect(find.byKey(const Key('word-history-event.new')), findsOneWidget);
    expect(
      find.byKey(const Key('word-history-attempt.middle')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('word-history-event.old')), findsOneWidget);
    final newest = tester.getTopLeft(
      find.byKey(const Key('word-history-event.new')),
    );
    final oldest = tester.getTopLeft(
      find.byKey(const Key('word-history-event.old')),
    );
    final middle = tester.getTopLeft(
      find.byKey(const Key('word-history-attempt.middle')),
    );
    expect(newest.dy, lessThan(middle.dy));
    expect(middle.dy, lessThan(oldest.dy));
  });

  testWidgets('word detail shows an empty history state', (tester) async {
    useTallSurface(tester);
    final pack = _pack();
    final word = _canonicalWord(pack.words.first);
    await tester.pumpWidget(
      _wordDetailScreen(
        LearningWordDetailData(
          planId: _planId,
          word: word,
          card: _card(
            word.key,
            due: _now.add(const Duration(days: 30)),
            scheduledDays: 30,
            state: LearningCardState.review,
          ),
          history: const [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('学习历史'), findsOneWidget);
    expect(find.text('还没有学习记录'), findsOneWidget);
  });
}
