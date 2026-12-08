import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/ui/app_card.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_config_controller.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_providers.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_summary_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/harness.dart';

void main() {
  testWidgets(
    'summary uses factual labels and shows every attempt without grades',
    (tester) async {
      useTallSurface(tester);
      final snapshot = _completedSnapshotWithThreeAttempts();

      await _pumpSummary(tester, snapshot);

      expect(find.text('练习结束'), findsOneWidget);
      expect(find.text('已作答'), findsWidgets);
      final skippedQuestionCard = find.ancestor(
        of: find.text('第 2 题'),
        matching: find.byType(AppCard),
      );
      expect(
        find.descendant(of: skippedQuestionCard, matching: find.text('已跳过')),
        findsOneWidget,
      );
      expect(find.text('尝试 1'), findsOneWidget);
      expect(find.text('尝试 2'), findsOneWidget);
      expect(find.text('尝试 3'), findsOneWidget);
      expect(find.textContaining('100 分'), findsNothing);
    },
  );

  testWidgets('reference-viewed badge appears only on following attempt', (
    tester,
  ) async {
    useTallSurface(tester);
    final snapshot = _snapshotWithReferenceViewedAttempt();

    await _pumpSummary(tester, snapshot);

    expect(find.text('重答前已查看参考表达'), findsOneWidget);
  });

  testWidgets('practice again preserves every original session config field', (
    tester,
  ) async {
    useTallSurface(tester);
    final snapshot = _completedSnapshot(
      languageCode: 'fr',
      languageName: 'French',
      topic: '工作复盘',
      exerciseMode: SentencePracticeExerciseMode.mixed,
      difficulty: SentencePracticeDifficulty.c1,
      questionCount: 9,
    );
    final started = <SentencePracticeConfig>[];
    const persisted = SentencePracticeSettings(
      exerciseMode: SentencePracticeExerciseMode.sentence,
      topic: '旅行',
      difficulty: SentencePracticeDifficulty.a1,
      questionCount: 2,
    );
    final persistence = _FakeConfigPersistence(settings: persisted);
    final router = _summaryRouter(snapshot);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sentencePracticeSessionSummaryProvider.overrideWith(
            (ref, sessionId) async => snapshot,
          ),
          sentencePracticeConfigPersistenceProvider.overrideWithValue(
            persistence,
          ),
          sentencePracticeStartCallbackProvider.overrideWithValue(({
            required config,
            cancelToken,
          }) async {
            started.add(config);
            return _session(
              id: 'session.new',
              languageCode: config.languageCode,
              languageName: config.languageName,
              topic: config.topic,
              exerciseMode: config.exerciseMode,
              difficulty: config.difficulty,
              questionCount: config.questionCount,
              status: SentencePracticeSessionStatus.inProgress,
            ).let(_emptySnapshot);
          }),
        ],
        child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('沿用本次练习的语言、题型、题材、难度和题目数。'), findsOneWidget);
    await tester.tap(find.text('用相同配置再练一次'));
    await tester.pumpAndSettle();

    expect(started, hasLength(1));
    expect(started.single.languageCode, 'fr');
    expect(started.single.languageName, 'French');
    expect(started.single.exerciseMode, SentencePracticeExerciseMode.mixed);
    expect(started.single.topic, '工作复盘');
    expect(started.single.difficulty, SentencePracticeDifficulty.c1);
    expect(started.single.questionCount, 9);
    expect(persistence.reads, 0);
    expect(find.textContaining('sessionId=session.new'), findsOneWidget);
  });
}

GoRouter _summaryRouter(SentencePracticeSessionSnapshot snapshot) => GoRouter(
  initialLocation:
      '${SentencePracticeSummaryScreen.route}?sessionId=${snapshot.session.id}',
  routes: [
    GoRoute(
      path: SentencePracticeSummaryScreen.route,
      builder: (context, state) => SentencePracticeSummaryScreen(
        sessionId: state.uri.queryParameters['sessionId']!,
      ),
    ),
    GoRoute(
      path: SentencePracticeScreen.route,
      builder: (context, state) => _LocationScreen(state.uri.toString()),
    ),
  ],
);

Future<void> _pumpSummary(
  WidgetTester tester,
  SentencePracticeSessionSnapshot snapshot,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sentencePracticeSessionSummaryProvider.overrideWith(
          (ref, sessionId) async => snapshot,
        ),
        sentencePracticeConfigPersistenceProvider.overrideWithValue(
          _FakeConfigPersistence(settings: SentencePracticeSettings.defaults),
        ),
      ],
      child: MaterialApp.router(
        theme: buildAppTheme(),
        routerConfig: _summaryRouter(snapshot),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _LocationScreen extends StatelessWidget {
  const _LocationScreen(this.location);

  final String location;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('目标页面')),
      body: Center(child: Text(location)),
    );
  }
}

class _FakeConfigPersistence implements SentencePracticeConfigPersistence {
  _FakeConfigPersistence({required this.settings});

  final SentencePracticeSettings settings;
  int reads = 0;

  @override
  Future<void> acknowledgePrivacyNotice() async {}

  @override
  Future<bool> hasAcknowledgedPrivacyNotice() async => true;

  @override
  Future<SentencePracticeSettings> readSettings() async {
    reads++;
    return settings;
  }
}

SentencePracticeSessionSnapshot _completedSnapshotWithThreeAttempts() {
  final session = _session(id: 'session.summary');
  final items = [
    _item(
      id: 'item.1',
      sessionId: session.id,
      index: 0,
      status: SentencePracticeItemStatus.completed,
    ),
    _item(
      id: 'item.2',
      sessionId: session.id,
      index: 1,
      status: SentencePracticeItemStatus.skipped,
    ),
  ];
  return SentencePracticeSessionSnapshot(
    session: session,
    items: items,
    attempts: [
      _attempt(itemId: 'item.1', number: 1, minute: 1),
      _attempt(itemId: 'item.1', number: 2, minute: 2),
      _attempt(itemId: 'item.1', number: 3, minute: 3),
    ],
  );
}

SentencePracticeSessionSnapshot _snapshotWithReferenceViewedAttempt() {
  final session = _session(id: 'session.reference');
  final item = _item(
    id: 'item.reference',
    sessionId: session.id,
    index: 0,
    status: SentencePracticeItemStatus.completed,
  );
  return SentencePracticeSessionSnapshot(
    session: session,
    items: [item],
    attempts: [
      _attempt(itemId: item.id, number: 1, minute: 1),
      _attempt(
        itemId: item.id,
        number: 2,
        minute: 2,
        referenceViewedBeforeAttempt: true,
      ),
      _attempt(itemId: item.id, number: 3, minute: 3),
    ],
  );
}

SentencePracticeSessionSnapshot _completedSnapshot({
  String languageCode = 'en',
  String languageName = 'English',
  String topic = '旅行',
  SentencePracticeExerciseMode exerciseMode =
      SentencePracticeExerciseMode.sentence,
  SentencePracticeDifficulty difficulty = SentencePracticeDifficulty.b1,
  int questionCount = 2,
}) {
  final session = _session(
    id: 'session.completed',
    languageCode: languageCode,
    languageName: languageName,
    topic: topic,
    exerciseMode: exerciseMode,
    difficulty: difficulty,
    questionCount: questionCount,
  );
  return _emptySnapshot(session);
}

SentencePracticeSessionSnapshot _emptySnapshot(
  SentencePracticeSession session,
) => SentencePracticeSessionSnapshot(
  session: session,
  items: const [],
  attempts: const [],
);

SentencePracticeSession _session({
  required String id,
  String languageCode = 'en',
  String languageName = 'English',
  String topic = '旅行',
  SentencePracticeExerciseMode exerciseMode =
      SentencePracticeExerciseMode.sentence,
  SentencePracticeDifficulty difficulty = SentencePracticeDifficulty.b1,
  int questionCount = 2,
  SentencePracticeSessionStatus status =
      SentencePracticeSessionStatus.completed,
}) {
  final created = DateTime.utc(2026, 1, 1, 8);
  return SentencePracticeSession(
    id: id,
    languageCode: languageCode,
    languageName: languageName,
    exerciseMode: exerciseMode,
    difficulty: difficulty,
    topic: topic,
    contentSource: SentencePracticeContentSource.topic,
    sourcePlanId: null,
    questionCount: questionCount,
    status: status,
    createdAt: created,
    updatedAt: created.add(const Duration(minutes: 30)),
    completedAt: status == SentencePracticeSessionStatus.completed
        ? created.add(const Duration(minutes: 30))
        : null,
  );
}

SentencePracticeItem _item({
  required String id,
  required String sessionId,
  required int index,
  required SentencePracticeItemStatus status,
}) {
  final created = DateTime.utc(2026, 1, 1, 8);
  return SentencePracticeItem(
    id: id,
    sessionId: sessionId,
    sortIndex: index,
    type: SentencePracticeQuestionType.sentence,
    prompt: SentencePracticeQuestionPrompt.sentence(
      targetExpression: index == 0 ? 'be supposed to' : 'would rather',
      targetExpressionGloss: index == 0 ? '本应该' : '宁愿',
      situation: '第 ${index + 1} 题情境',
      instruction: '请用目标表达写一句话。',
      suggestedSentenceCount: 1,
    ),
    status: status,
    createdAt: created.add(Duration(minutes: index)),
    completedAt: status == SentencePracticeItemStatus.pending
        ? null
        : created.add(Duration(minutes: index + 10)),
  );
}

SentencePracticeAttempt _attempt({
  required String itemId,
  required int number,
  required int minute,
  bool referenceViewedBeforeAttempt = false,
}) {
  return SentencePracticeAttempt(
    id: 'attempt.$itemId.$number',
    itemId: itemId,
    attemptNumber: number,
    inputMode: SentencePracticeInputMode.text,
    answerText: 'Answer attempt $number.',
    referenceViewedBeforeAttempt: referenceViewedBeforeAttempt,
    status: SentencePracticeAttemptStatus.graded,
    feedback: const SentencePracticeFeedback(
      taskFit: '切题。',
      grammar: '语法清楚。',
      naturalness: '表达自然。',
      referenceAnswer: 'This is the reference answer.',
    ),
    createdAt: DateTime.utc(2026, 1, 1, 8, minute),
    gradedAt: DateTime.utc(
      2026,
      1,
      1,
      8,
      minute,
    ).add(const Duration(seconds: 10)),
  );
}

extension<T> on T {
  R let<R>(R Function(T value) transform) => transform(this);
}
