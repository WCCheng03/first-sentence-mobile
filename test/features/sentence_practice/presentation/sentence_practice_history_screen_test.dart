import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_providers.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_repository.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_history_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/presentation/sentence_practice_summary_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import '../../../support/harness.dart';

void main() {
  testWidgets(
    'history routes in-progress to practice and completed to summary',
    (tester) async {
      useTallSurface(tester);
      await _pumpHistory(tester, [
        _summary(
          id: 'session.progress',
          topic: '旅行',
          status: SentencePracticeSessionStatus.inProgress,
        ),
        _summary(
          id: 'session.completed',
          topic: '旅行',
          status: SentencePracticeSessionStatus.completed,
        ),
      ]);

      await tester.tap(find.text('进行中的旅行练习'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('/learning/sentence-practice/session'),
        findsOneWidget,
      );

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('已结束的旅行练习'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('/learning/sentence-practice/summary'),
        findsOneWidget,
      );
    },
  );

  testWidgets('history lists newest sessions first', (tester) async {
    useTallSurface(tester);
    final older = _summary(
      id: 'session.older',
      topic: '旧练习',
      createdAt: DateTime.utc(2026, 1, 1, 8),
    );
    final newer = _summary(
      id: 'session.newer',
      topic: '新练习',
      createdAt: DateTime.utc(2026, 1, 2, 8),
    );

    await _pumpHistory(tester, [older, newer]);

    expect(find.text('已结束的旧练习'), findsOneWidget);
    expect(find.text('已结束的新练习'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('已结束的新练习')).dy,
      lessThan(tester.getTopLeft(find.text('已结束的旧练习')).dy),
    );
  });

  testWidgets(
    'delete one requires confirmation and deletes only that session',
    (tester) async {
      useTallSurface(tester);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = _RecordingRepository(db);
      await _pumpHistory(tester, [
        _summary(id: 'session.only', topic: '旅行'),
      ], repository: repository);

      await tester.tap(
        find.byKey(const Key('delete-sentence-practice-session')),
      );
      await tester.pumpAndSettle();
      expect(find.text('同时删除全部题目和尝试'), findsOneWidget);

      await tester.tap(find.text('确认删除'));
      await tester.pumpAndSettle();

      expect(repository.deleteCalls, 1);
      expect(repository.deletedSessionIds, ['session.only']);
    },
  );

  testWidgets(
    'clear all requires confirmation and clears every practice record',
    (tester) async {
      useTallSurface(tester);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = _RecordingRepository(db);
      await _pumpHistory(tester, [
        _summary(id: 'session.one', topic: '旅行'),
      ], repository: repository);

      await tester.tap(
        find.byKey(const Key('clear-sentence-practice-history')),
      );
      await tester.pumpAndSettle();
      expect(find.text('清空全部练习记录'), findsOneWidget);

      await tester.tap(find.text('确认清空'));
      await tester.pumpAndSettle();

      expect(repository.clearCalls, 1);
    },
  );

  testWidgets('in-progress sessions can be deleted', (tester) async {
    useTallSurface(tester);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = _RecordingRepository(db);
    await _pumpHistory(tester, [
      _summary(
        id: 'session.progress',
        topic: '旅行',
        status: SentencePracticeSessionStatus.inProgress,
      ),
    ], repository: repository);

    await tester.tap(find.byKey(const Key('delete-sentence-practice-session')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认删除'));
    await tester.pumpAndSettle();

    expect(repository.deleteCalls, 1);
    expect(repository.deletedSessionIds, ['session.progress']);
  });

  testWidgets('empty history does not offer clear all', (tester) async {
    useTallSurface(tester);
    await _pumpHistory(tester, const []);

    expect(find.text('暂无练习记录'), findsOneWidget);
    expect(
      find.byKey(const Key('clear-sentence-practice-history')),
      findsNothing,
    );
  });

  test('routes use the task 12 route constants', () {
    expect(
      SentencePracticeSummaryScreen.route,
      '/learning/sentence-practice/summary',
    );
    expect(
      SentencePracticeHistoryScreen.route,
      '/learning/sentence-practice/history',
    );
  });
}

Future<void> _pumpHistory(
  WidgetTester tester,
  List<SentencePracticeSessionSummary> summaries, {
  SentencePracticeRepository? repository,
}) async {
  final router = GoRouter(
    initialLocation: SentencePracticeHistoryScreen.route,
    routes: [
      GoRoute(
        path: SentencePracticeHistoryScreen.route,
        builder: (context, state) => const SentencePracticeHistoryScreen(),
      ),
      GoRoute(
        path: SentencePracticeScreen.route,
        builder: (context, state) => _LocationScreen(state.uri.toString()),
      ),
      GoRoute(
        path: SentencePracticeSummaryScreen.route,
        builder: (context, state) => _LocationScreen(state.uri.toString()),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sentencePracticeHistoryProvider.overrideWith(
          (ref) => Stream.value(summaries),
        ),
        if (repository != null)
          sentencePracticeRepositoryProvider.overrideWithValue(repository),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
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

class _RecordingRepository extends SentencePracticeRepository {
  _RecordingRepository(super.database);

  int deleteCalls = 0;
  int clearCalls = 0;
  final List<String> deletedSessionIds = [];

  @override
  Future<void> deleteSession(String sessionId) async {
    deleteCalls++;
    deletedSessionIds.add(sessionId);
  }

  @override
  Future<void> clearAll() async {
    clearCalls++;
  }
}

SentencePracticeSessionSummary _summary({
  required String id,
  required String topic,
  SentencePracticeSessionStatus status =
      SentencePracticeSessionStatus.completed,
  DateTime? createdAt,
}) {
  final created = createdAt ?? DateTime.utc(2026, 1, 1, 8);
  return SentencePracticeSessionSummary(
    sessionId: id,
    languageCode: 'en',
    languageName: 'English',
    exerciseMode: SentencePracticeExerciseMode.sentence,
    difficulty: SentencePracticeDifficulty.b1,
    topic: topic,
    questionCount: 2,
    status: status,
    createdAt: created,
    updatedAt: created.add(const Duration(minutes: 20)),
    answeredItemCount: status == SentencePracticeSessionStatus.completed
        ? 2
        : 1,
    skippedItemCount: 0,
    attemptCount: status == SentencePracticeSessionStatus.completed ? 3 : 1,
    retryCount: status == SentencePracticeSessionStatus.completed ? 1 : 0,
  );
}
