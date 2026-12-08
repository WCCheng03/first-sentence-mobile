import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/ui/app_card.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_activity_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/widgets/learning_month_calendar.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);

LearningPlan _plan() => LearningPlan(
  id: 'plan.activity',
  languageCode: 'en',
  materialIds: const [],
  dailyNewCount: 2,
  createdAt: _now,
  updatedAt: _now,
);

CanonicalWord _word(String headword) => CanonicalWord(
  key: 'word.$headword',
  languageCode: 'en',
  headword: headword,
  definitions: ['definition of $headword'],
  senseKey: headword,
  forms: [LearningForm(key: 'base', text: headword)],
);

LearningActivityData _activity({
  required DateTime month,
  List<LearningDayActivity> days = const [],
  int newWordCount = 0,
  int reviewEventCount = 0,
}) => LearningActivityData(
  plan: _plan(),
  month: month,
  days: days,
  activeDayCount: days.length,
  newWordCount: newWordCount,
  reviewEventCount: reviewEventCount,
);

LearningDayActivity _day({
  required String localDate,
  List<LearningActivityWord> newWords = const [],
  List<LearningActivityWord> reviewedWords = const [],
}) => LearningDayActivity(
  localDate: localDate,
  newWords: newWords,
  reviewedWords: reviewedWords,
);

Widget _screen({
  DateTime? initialDate,
  required Map<DateTime, LearningActivityData?> activityByMonth,
  double textScale = 1,
}) {
  final router = GoRouter(
    initialLocation: '/learning/records',
    routes: [
      GoRoute(
        path: '/learning/records',
        builder: (_, __) => LearningActivityScreen(initialDate: initialDate),
      ),
      GoRoute(
        path: '/word',
        builder: (_, state) =>
            Scaffold(body: Center(child: Text(state.uri.toString()))),
      ),
    ],
  );
  final overrides = <Override>[
    learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
    for (final entry in activityByMonth.entries)
      learningActivityProvider(entry.key)
          .overrideWith((ref) => Stream.value(entry.value)),
  ];
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp.router(
      theme: buildAppTheme(),
      routerConfig: router,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
    ),
  );
}

void main() {
  testWidgets('records default to current month and today', (tester) async {
    final october = DateTime(2026, 10);
    await tester.pumpWidget(
      _screen(
        activityByMonth: {
          october: _activity(
            month: october,
            days: [_day(localDate: '2026-10-22')],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('学习记录'), findsOneWidget);
    expect(find.text('2026 年 10 月'), findsOneWidget);
    expect(find.text('10 月 22 日 · 周四'), findsOneWidget);
    final today = find.byKey(const Key('activity-day-2026-10-22'));
    expect(today, findsOneWidget);
    final todaySize = tester.getSize(today);
    expect(todaySize.width, greaterThanOrEqualTo(48));
    expect(todaySize.height, greaterThanOrEqualTo(48));
  });

  testWidgets('records use aligned card and content insets', (tester) async {
    final october = DateTime(2026, 10);
    await tester.pumpWidget(
      _screen(activityByMonth: {october: _activity(month: october)}),
    );
    await tester.pumpAndSettle();

    final calendarCard = find
        .ancestor(
          of: find.byType(LearningMonthCalendar),
          matching: find.byType(AppCard),
        )
        .first;
    final calendarCardRect = tester.getRect(calendarCard);
    expect(calendarCardRect.left, closeTo(AppSpacing.md, 0.1));
    final summaryRect = tester.getRect(find.text('学习 0 天'));
    expect(
      summaryRect.left - calendarCardRect.left,
      closeTo(AppSpacing.lg, 0.1),
    );
  });

  testWidgets('records select date from query', (tester) async {
    final september = DateTime(2026, 9);
    await tester.pumpWidget(
      _screen(
        initialDate: DateTime(2026, 9, 14),
        activityByMonth: {
          september: _activity(
            month: september,
            days: [_day(localDate: '2026-09-14')],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2026 年 9 月'), findsOneWidget);
    expect(find.text('9 月 14 日 · 周一'), findsOneWidget);
  });

  testWidgets('records clamp a future query date to the current month', (
    tester,
  ) async {
    final october = DateTime(2026, 10);
    final november = DateTime(2026, 11);
    await tester.pumpWidget(
      _screen(
        initialDate: DateTime(2026, 11, 14),
        activityByMonth: {
          october: _activity(month: october),
          november: _activity(month: november),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('2026 年 10 月'), findsOneWidget);
    expect(find.text('10 月 22 日 · 周四'), findsOneWidget);
    final today = find.byKey(const Key('activity-day-2026-10-22'));
    expect(today, findsOneWidget);
    final todaySize = tester.getSize(today);
    expect(todaySize.width, greaterThanOrEqualTo(48));
    expect(todaySize.height, greaterThanOrEqualTo(48));
    expect(find.text('2026 年 11 月'), findsNothing);
  });

  testWidgets('records switch to previous month and disable future', (
    tester,
  ) async {
    final october = DateTime(2026, 10);
    final september = DateTime(2026, 9);
    await tester.pumpWidget(
      _screen(
        activityByMonth: {
          october: _activity(month: october),
          september: _activity(
            month: september,
            days: [_day(localDate: '2026-09-12')],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('records-next-month')))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byKey(const Key('records-previous-month')));
    await tester.pumpAndSettle();

    expect(find.text('2026 年 9 月'), findsOneWidget);
    expect(find.text('9 月 12 日 · 周六'), findsOneWidget);
  });

  testWidgets('records show new and review groups', (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final october = DateTime(2026, 10);
    await tester.pumpWidget(
      _screen(
        activityByMonth: {
          october: _activity(
            month: october,
            newWordCount: 1,
            reviewEventCount: 2,
            days: [
              _day(
                localDate: '2026-10-22',
                newWords: [
                  LearningActivityWord(
                    wordKey: 'word.study',
                    word: _word('study'),
                  ),
                ],
                reviewedWords: [
                  LearningActivityWord(
                    wordKey: 'word.learn',
                    word: _word('learn'),
                    reviewCount: 2,
                  ),
                ],
              ),
            ],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('新学'), findsNWidgets(2));
    expect(find.text('复习'), findsOneWidget);
    expect(find.text('study'), findsOneWidget);
    expect(find.text('learn'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('activity-word-word.learn')),
        matching: find.text('复习 2 次'),
      ),
      findsOneWidget,
    );
    final calendarCard = find
        .ancestor(
          of: find.byType(LearningMonthCalendar),
          matching: find.byType(AppCard),
        )
        .first;
    final wordCard = find.byKey(const Key('activity-word-word.study'));
    expect(
      tester.getRect(wordCard).left,
      closeTo(tester.getRect(calendarCard).left, 0.1),
    );
  });

  testWidgets('records show empty day and empty month states', (tester) async {
    final october = DateTime(2026, 10);
    await tester.pumpWidget(
      _screen(activityByMonth: {october: _activity(month: october)}),
    );
    await tester.pumpAndSettle();

    expect(find.text('这个月还没有学习记录'), findsOneWidget);
    expect(find.text('学习 0 天'), findsOneWidget);
  });

  testWidgets('records show day empty state inside an active month', (
    tester,
  ) async {
    final october = DateTime(2026, 10);
    await tester.pumpWidget(
      _screen(
        initialDate: DateTime(2026, 10, 9),
        activityByMonth: {
          october: _activity(
            month: october,
            days: [_day(localDate: '2026-10-08')],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('这一天没有学习记录'), findsOneWidget);
    expect(find.text('这个月还没有学习记录'), findsNothing);
  });

  testWidgets('records open word detail from a word row', (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final october = DateTime(2026, 10);
    await tester.pumpWidget(
      _screen(
        activityByMonth: {
          october: _activity(
            month: october,
            newWordCount: 1,
            days: [
              _day(
                localDate: '2026-10-22',
                newWords: [
                  LearningActivityWord(
                    wordKey: 'word.study',
                    word: _word('study'),
                  ),
                ],
              ),
            ],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('activity-word-word.study')));
    await tester.pumpAndSettle();

    expect(
      find.text('/word?planId=plan.activity&wordId=word.study'),
      findsOneWidget,
    );
  });

  testWidgets('records remain usable with 3x text', (tester) async {
    final october = DateTime(2026, 10);
    await tester.pumpWidget(
      _screen(
        textScale: 3,
        activityByMonth: {
          october: _activity(
            month: october,
            days: [
              _day(
                localDate: '2026-10-22',
                newWords: [
                  LearningActivityWord(
                    wordKey: 'word.study',
                    word: _word('study'),
                  ),
                ],
              ),
            ],
          ),
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(Scrollable), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
