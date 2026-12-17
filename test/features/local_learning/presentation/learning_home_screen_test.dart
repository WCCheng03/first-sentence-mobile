import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/ui/stat_tile.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_progress_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_home_screen.dart';
import 'package:first_sentence_mobile/features/sentence_practice/application/sentence_practice_providers.dart';

import 'package:drift/native.dart';

import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';

import '../../../support/harness.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);

LearningWord _word({
  String id = 'sample.word',
  String headword = 'study',
  List<LearningQuestion>? questions,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: 'learning',
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: const ['学习'],
    questions:
        questions ??
        [
          LearningQuestion(
            id: '$id.question',
            wordId: id,
            type: LearningQuestionType.choice,
            stem: 'Choose the meaning of $headword.',
            options: const ['学习', '旅行'],
            answers: const ['学习'],
          ),
        ],
  );
}

LearningCard _card(LearningPlan plan, String wordKey) {
  return LearningCard(
    cardId: 1,
    cardKey: cardKeyFor(plan.id, wordKey),
    planId: plan.id,
    wordId: wordKey,
    stability: 0,
    difficulty: 0,
    due: _now,
    elapsedDays: 0,
    scheduledDays: 0,
    reps: 0,
    lapses: 0,
    state: LearningCardState.newCard,
    createdAt: _now,
    updatedAt: _now,
  );
}

ResourceMaterialSummary _material(String id, String title) {
  return ResourceMaterialSummary(
    id: id,
    title: title,
    languageCode: 'en',
    languageName: '英语',
    wordCount: 10,
    questionCount: 10,
    isBuiltin: false,
    contentHash: 'hash-$id',
    createdAt: _now,
    updatedAt: _now,
  );
}

LearningHomeData _sampleHomeData({
  String title = '英语入门示例',
  int completedCount = 0,
  List<ResourceMaterialSummary>? materials,
}) {
  final resolvedMaterials =
      materials ?? [_material(builtinSamplePackId, title)];
  final plan = LearningPlan(
    id: 'plan.sample',
    languageCode: 'en',
    materialIds: [for (final material in resolvedMaterials) material.id],
    dailyNewCount: 10,
    createdAt: _now,
    updatedAt: _now,
  );
  final pack = LearningPack(
    id: builtinSamplePackId,
    version: 1,
    title: title,
    language: const LearningLanguage(
      code: 'en',
      name: '英语',
      nativeName: 'English',
    ),
    words: [
      _word(),
      _word(id: 'sample.word.2', headword: 'learn'),
    ],
  );
  final words = buildCanonicalWords([
    for (final word in pack.words)
      SourceWord(packId: pack.id, languageCode: pack.language.code, word: word),
  ]);
  final cards = [for (final word in words) _card(plan, word.key)];
  final items = <DailyStudyItemView>[
    for (var index = 0; index < words.length; index++)
      DailyStudyItemView(
        item: DailyItem(
          planId: plan.id,
          localDate: '2026-10-22',
          wordId: words[index].key,
          itemType: DailyItemType.newItem,
          status: index < completedCount
              ? DailyItemStatus.done
              : DailyItemStatus.pending,
          createdAt: _now,
        ),
        word: words[index],
        card: cards[index],
      ),
  ];
  return LearningHomeData(
    plan: plan,
    materials: resolvedMaterials,
    overview: const LearningOverview(
      totalCount: 20,
      learnedCount: 5,
      masteredCount: 2,
      dueCount: 3,
      completedDayCount: 1,
    ),
    today: StudyDay(
      planId: plan.id,
      localDate: '2026-10-22',
      newItems: items,
      reviewItems: const [],
    ),
  );
}

LearningActivityData _sampleActivityData(LearningHomeData home) {
  return LearningActivityData(
    plan: home.plan,
    month: DateTime(2026, 10),
    days: [
      LearningDayActivity(
        localDate: '2026-10-08',
        newWords: const [
          LearningActivityWord(wordKey: 'sample.word', word: null),
        ],
        reviewedWords: const [
          LearningActivityWord(
            wordKey: 'sample.word.2',
            word: null,
            reviewCount: 2,
          ),
        ],
      ),
      LearningDayActivity(
        localDate: '2026-10-22',
        newWords: const [
          LearningActivityWord(wordKey: 'sample.word.3', word: null),
        ],
        reviewedWords: const [],
      ),
    ],
    activeDayCount: 2,
    newWordCount: 2,
    reviewEventCount: 2,
  );
}

void _usePhoneSurface(WidgetTester tester, {Size size = const Size(360, 640)}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.view.padding = const FakeViewPadding(top: 24);
  addTearDown(tester.view.reset);
}

Widget _screenWithHome(
  LearningHomeData? data, {
  LearningSetupStatus? setupStatus,
  int inProgressCount = 0,
  LearningActivityData? activity,
}) {
  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, __) => Scaffold(
          body: const SafeArea(bottom: false, child: LearningHomeScreen()),
          bottomNavigationBar: NavigationBar(
            selectedIndex: 0,
            destinations: [
              NavigationDestination(
                icon: Icon(Icons.school_outlined),
                selectedIcon: Icon(Icons.school),
                label: '学习',
              ),
              NavigationDestination(
                icon: Icon(Icons.forum_outlined),
                selectedIcon: Icon(Icons.forum),
                label: 'AI 对话',
              ),
              NavigationDestination(
                icon: Icon(Icons.more_horiz_outlined),
                selectedIcon: Icon(Icons.more_horiz),
                label: '更多',
              ),
            ],
          ),
        ),
      ),
      for (final path in const [
        '/session',
        '/learning/data',
        '/learning/data/languages',
        '/learning/data/materials/import',
        '/learning/transfer/import',
        '/learning/generate',
        '/learning/sentence-practice',
        '/learning/sentence-practice/history',
        '/stats',
        '/learning/records',
        '/plan',
      ])
        GoRoute(
          path: path,
          builder: (_, state) =>
              Scaffold(body: Center(child: Text(state.uri.toString()))),
        ),
    ],
  );
  return ProviderScope(
    overrides: [
      learningHomeProvider.overrideWithValue(
        AsyncData<LearningHomeData?>(data),
      ),
      learningSetupStatusProvider.overrideWithValue(
        AsyncData(
          setupStatus ??
              const LearningSetupStatus(
                hasLanguage: false,
                hasContent: false,
                hasPlan: false,
              ),
        ),
      ),
      sentencePracticeInProgressCountProvider.overrideWith(
        (ref) => Stream<int>.value(inProgressCount),
      ),
      learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
      learningActivitySnapshotProvider(DateTime(2026, 10))
          .overrideWith((ref) => Future.value(activity)),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

class _FakeConfigTransferService implements ConfigTransferService {
  @override
  Future<String> encryptApiKeysForSnapshot(
    SpaceId space, {
    required String password,
  }) async => '{}';

  @override
  Future<TransferApiKeys> decryptApiKeysFromSnapshot(
    String envelopeJson, {
    required String password,
  }) async => const TransferApiKeys();

  @override
  Future<void> restoreApiKeysForSnapshot(
    SpaceId space, {
    required TransferApiKeys keys,
    required TransferConflictMode mode,
    AiConfigRestoreResult? configResult,
  }) async {}

  @override
  Future<Set<String>> snapshotApiKeyProfileIds(SpaceId space) async =>
      const <String>{};

  @override
  Future<void> clearApiKeysForSnapshot(
    SpaceId space, {
    required Set<String> profileIds,
  }) async {}
}

class _SpyStudyRepository extends StudyRepository {
  _SpyStudyRepository(
    super.database, {
    required super.clock,
    required super.library,
  });

  int loadOrCreateDayCalls = 0;
  int reconcileTodayCalls = 0;

  @override
  Future<StudyDay> loadOrCreateDay({
    required LearningPlan plan,
    required LearningClock clock,
  }) {
    loadOrCreateDayCalls++;
    return super.loadOrCreateDay(plan: plan, clock: clock);
  }

  @override
  Future<void> reconcileTodayForPlan(LearningPlan plan, DateTime now) {
    reconcileTodayCalls++;
    return super.reconcileTodayForPlan(plan, now);
  }
}

void main() {
  testWidgets('compact plan and today metrics stay on one row at 360px', (
    tester,
  ) async {
    _usePhoneSurface(tester);
    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    final plan = find.byKey(const Key('learning-plan-overview-card'));
    final today = find.byKey(const Key('today-task-card'));

    expect(
      find.descendant(of: plan, matching: find.byType(StatTile)),
      findsNothing,
    );
    expect(
      find.descendant(of: today, matching: find.byType(StatTile)),
      findsNothing,
    );

    double labelY(Finder card, String label) => tester
        .getCenter(find.descendant(of: card, matching: find.text(label)))
        .dy;

    expect(labelY(plan, '已学'), closeTo(labelY(plan, '已掌握'), 0.1));
    expect(labelY(plan, '已学'), closeTo(labelY(plan, '学习日'), 0.1));
    expect(labelY(today, '新词'), closeTo(labelY(today, '待复习'), 0.1));
    expect(labelY(today, '新词'), closeTo(labelY(today, '已完成'), 0.1));
  });

  testWidgets('activity card shows current month summary and active dates', (
    tester,
  ) async {
    _usePhoneSurface(tester);
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(home, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('learning-activity-card')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-activity-card')), findsOneWidget);
    expect(find.text('2026 年 10 月'), findsOneWidget);
    expect(find.text('学习 2 天'), findsOneWidget);
    expect(find.text('新学 2 词'), findsOneWidget);
    expect(find.text('复习 2 次'), findsOneWidget);
    final activeDay = find.byKey(const Key('activity-day-2026-10-08'));
    expect(activeDay, findsOneWidget);
    final daySize = tester.getSize(activeDay);
    expect(daySize.width, greaterThanOrEqualTo(48));
    expect(daySize.height, greaterThanOrEqualTo(48));
  });

  testWidgets('home cards share bounds with consistent activity insets', (
    tester,
  ) async {
    _usePhoneSurface(tester, size: const Size(360, 900));
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(home, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();

    final planRect = tester.getRect(
      find.byKey(const Key('learning-plan-overview-card')),
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('learning-plan-overview-card')),
        matching: find.byType(ColoredBox),
      ),
      findsNothing,
    );
    final todayRect = tester.getRect(find.byKey(const Key('today-task-card')));
    final practiceRect = tester.getRect(
      find.byKey(const Key('sentence-practice-home-card')),
    );
    final activity = find.byKey(const Key('learning-activity-card'));
    await tester.scrollUntilVisible(
      activity,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final activityRect = tester.getRect(activity);

    for (final rect in [planRect, todayRect, practiceRect]) {
      expect(rect.left, closeTo(activityRect.left, 0.1));
      expect(rect.right, closeTo(activityRect.right, 0.1));
    }
    final titleRect = tester.getRect(
      find.descendant(of: activity, matching: find.textContaining('年')),
    );
    final buttonRect = tester.getRect(
      find.byKey(const Key('learning-activity-view-all')),
    );
    expect(titleRect.left - activityRect.left, closeTo(AppSpacing.lg, 0.1));
    expect(buttonRect.left - activityRect.left, closeTo(AppSpacing.lg, 0.1));
  });

  testWidgets('active home date opens records with selected date', (
    tester,
  ) async {
    _usePhoneSurface(tester, size: const Size(360, 900));
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(home, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('activity-day-2026-10-08')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('activity-day-2026-10-08')));
    await tester.pumpAndSettle();

    expect(find.text('/learning/records?date=2026-10-08'), findsOneWidget);
  });

  testWidgets('inactive home date does not navigate', (tester) async {
    _usePhoneSurface(tester);
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(home, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('activity-day-2026-10-09')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(
      find.byKey(const Key('activity-day-2026-10-09')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();

    expect(find.byType(LearningHomeScreen), findsOneWidget);
    expect(find.textContaining('/learning/records'), findsNothing);
  });

  testWidgets('view all records opens records without date', (tester) async {
    _usePhoneSurface(tester, size: const Size(360, 900));
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(home, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('learning-activity-view-all')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    final button = tester.widget<FilledButton>(
      find.byKey(const Key('learning-activity-view-all')),
    );
    button.onPressed!();
    await tester.pumpAndSettle();

    expect(find.text('/learning/records'), findsOneWidget);
  });

  testWidgets('no plan hides activity card', (tester) async {
    _usePhoneSurface(tester);
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(null, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-activity-card')), findsNothing);
  });

  testWidgets('activity card remains usable at 3x text', (tester) async {
    _usePhoneSurface(tester, size: const Size(360, 900));
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(home, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('learning-activity-card')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-activity-card')), findsOneWidget);
    for (final text in ['学习 2 天', '新学 2 词', '复习 2 次']) {
      expect(tester.widget<Text>(find.text(text)).maxLines, isNull);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('practice actions are ordered and only width-shrunk', (
    tester,
  ) async {
    _usePhoneSurface(tester);
    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    final card = find.byKey(const Key('sentence-practice-home-card'));
    final history = find.byKey(const Key('sentence-practice-history'));
    final start = find.byKey(const Key('sentence-practice-start'));

    expect(
      find.descendant(
        of: card,
        matching: find.byIcon(Icons.record_voice_over_outlined),
      ),
      findsNothing,
    );
    expect(find.text('查看记录'), findsOneWidget);
    expect(find.text('开始训练'), findsOneWidget);
    expect(
      tester.getTopLeft(history).dx,
      lessThan(tester.getTopLeft(start).dx),
    );

    final historySize = tester.getSize(history);
    final startSize = tester.getSize(start);
    expect(historySize.width, lessThan(startSize.width));
    expect(historySize.height, closeTo(startSize.height, 0.1));
  });

  testWidgets('all learning cards remain reachable with scrolling at 360x640', (
    tester,
  ) async {
    _usePhoneSurface(tester);
    final home = _sampleHomeData();
    await tester.pumpWidget(
      _screenWithHome(home, activity: _sampleActivityData(home)),
    );
    await tester.pumpAndSettle();

    final plan = find.byKey(const Key('learning-plan-overview-card'));
    final today = find.byKey(const Key('today-task-card'));
    final practice = find.byKey(const Key('sentence-practice-home-card'));
    final activity = find.byKey(const Key('learning-activity-card'));
    final nav = find.byType(NavigationBar);

    expect(tester.getTopLeft(plan).dy, lessThan(tester.getTopLeft(today).dy));
    expect(
      tester.getTopLeft(plan).dy,
      lessThan(tester.getTopLeft(practice).dy),
    );
    expect(
      tester.getBottomRight(practice).dy,
      lessThanOrEqualTo(tester.getTopLeft(nav).dy),
    );

    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    await tester.scrollUntilVisible(
      activity,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(activity, findsOneWidget);
  });

  for (final state in [
    (
      name: 'empty',
      status: const LearningSetupStatus(
        hasLanguage: false,
        hasContent: false,
        hasPlan: false,
      ),
    ),
    (
      name: 'language only',
      status: const LearningSetupStatus(
        hasLanguage: true,
        hasContent: false,
        hasPlan: false,
        languageCount: 1,
      ),
    ),
    (
      name: 'language and content',
      status: const LearningSetupStatus(
        hasLanguage: true,
        hasContent: true,
        hasPlan: false,
        languageCount: 1,
        contentPackCount: 1,
      ),
    ),
  ]) {
    testWidgets(
      'setup and practice cards fit without a plan at 360x640 (${state.name})',
      (tester) async {
        _usePhoneSurface(tester);
        await tester.pumpWidget(
          _screenWithHome(null, setupStatus: state.status),
        );
        await tester.pumpAndSettle();

        final setup = find.byKey(const Key('learning-setup-card'));
        final practice = find.byKey(const Key('sentence-practice-home-card'));
        final nav = find.byType(NavigationBar);

        expect(setup, findsOneWidget);
        expect(practice, findsOneWidget);
        expect(
          tester.getBottomRight(practice).dy,
          lessThanOrEqualTo(tester.getTopLeft(nav).dy),
        );
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        expect(scrollable.position.maxScrollExtent, 0);
      },
    );
  }

  testWidgets('long plan title truncates without growing the cards', (
    tester,
  ) async {
    _usePhoneSurface(tester);
    const title = '英语入门示例与旅行商务综合学习资料超长标题';
    await tester.pumpWidget(_screenWithHome(_sampleHomeData(title: title)));
    await tester.pumpAndSettle();

    final titleText = tester.widget<Text>(find.text(title));
    expect(titleText.maxLines, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large text keeps a scroll fallback', (tester) async {
    _usePhoneSurface(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('3x text keeps compact metrics untruncated', (tester) async {
    _usePhoneSurface(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    final plan = find.byKey(const Key('learning-plan-overview-card'));
    final today = find.byKey(const Key('today-task-card'));

    await tester.scrollUntilVisible(
      today,
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    for (final label in ['新词', '待复习', '已完成']) {
      final text = tester.widget<Text>(
        find.descendant(of: today, matching: find.text(label)),
      );
      expect(text.maxLines, isNull);
    }
    await tester.scrollUntilVisible(
      plan,
      -400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    for (final label in ['已学', '已掌握', '学习日']) {
      final text = tester.widget<Text>(
        find.descendant(of: plan, matching: find.text(label)),
      );
      expect(text.maxLines, isNull);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('3x text stacks practice actions without overflow', (
    tester,
  ) async {
    _usePhoneSurface(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(_screenWithHome(null, inProgressCount: 2));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('sentence-practice-home-card')),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    final history = find.byKey(const Key('sentence-practice-history'));
    final start = find.byKey(const Key('sentence-practice-start'));
    final historyRect = tester.getRect(history);
    final startRect = tester.getRect(start);

    expect(historyRect.top, lessThan(startRect.top));
    expect(historyRect.width, closeTo(startRect.width, 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('review count uses semantic amber text color', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    final today = find.byKey(const Key('today-task-card'));
    final reviewValue = tester.widget<Text>(
      find.descendant(of: today, matching: find.text('0')),
    );
    expect(reviewValue.style?.color, AppTokens.light().amberText);
  });

  testWidgets('learning home shows independent practice entry without a plan', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(null));
    await tester.pumpAndSettle();

    expect(find.text('AI 造句专项'), findsOneWidget);
    expect(find.text('造句 · 中译 · 文字或语音作答'), findsNothing);
    expect(find.text('开始训练'), findsOneWidget);
    expect(find.text('查看记录'), findsOneWidget);
  });

  testWidgets('practice entry never changes today task copy or progress', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    expect(find.text('开始今日任务'), findsOneWidget);
    expect(find.byKey(const Key('today-task-progress')), findsOneWidget);
    expect(find.text('开始训练'), findsOneWidget);
  });

  testWidgets('in-progress count stays in practice card only', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(null, inProgressCount: 2));
    await tester.pumpAndSettle();

    expect(find.text('2 个进行中'), findsOneWidget);
    expect(find.textContaining('角标'), findsNothing);
  });

  testWidgets('practice entry opens setup without a learning plan', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(null));
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始训练'));
    await tester.pumpAndSettle();

    expect(find.text('/learning/sentence-practice'), findsOneWidget);
  });

  testWidgets('history button opens the sentence practice history route', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(null));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('sentence-practice-history')));
    await tester.pumpAndSettle();

    expect(find.text('/learning/sentence-practice/history'), findsOneWidget);
  });

  testWidgets('first launch shows sample plan and start button', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    expect(find.text('英语入门示例'), findsOneWidget);
    expect(find.text('开始今日任务'), findsOneWidget);
  });

  testWidgets(
    'plan and progress share one compact card while today stays separate',
    (tester) async {
      useTallSurface(tester);
      await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
      await tester.pumpAndSettle();

      final combined = find.byKey(const Key('learning-plan-overview-card'));
      expect(combined, findsOneWidget);
      expect(
        find.descendant(of: combined, matching: find.text('英语入门示例')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: combined, matching: find.textContaining('学习进度')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: combined, matching: find.text('查看统计')),
        findsNothing,
      );
      expect(
        find.descendant(of: combined, matching: find.text('每日 10 个新词')),
        findsNothing,
      );
      expect(
        find.descendant(of: combined, matching: find.text('当前计划')),
        findsNothing,
      );
      expect(
        find.descendant(of: combined, matching: find.text('待复习')),
        findsNothing,
      );
      expect(find.byKey(const Key('learning-progress-card')), findsNothing);
      expect(find.byKey(const Key('today-task-card')), findsOneWidget);
    },
  );

  testWidgets('start button opens the local session route', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(_sampleHomeData()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('开始今日任务'));
    await tester.pumpAndSettle();

    expect(find.text('/session'), findsOneWidget);
  });

  testWidgets('a multi-material plan summarizes materials without domains', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithHome(
        _sampleHomeData(
          materials: [_material('pack.a', '旅行英语'), _material('pack.b', '商务英语')],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('英语 · 2 份资源素材'), findsOneWidget);
    expect(find.textContaining('领域'), findsNothing);
  });

  testWidgets('a plan without materials asks for reselection', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithHome(_sampleHomeData(materials: const [])),
    );
    await tester.pumpAndSettle();

    expect(find.text('当前计划需要重新选择资源素材'), findsOneWidget);
    expect(find.text('英语入门示例'), findsNothing);
    final startButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '开始今日任务'),
    );
    expect(startButton.onPressed, isNull);
  });

  testWidgets('no language prioritizes adding a language', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithHome(
        null,
        setupStatus: const LearningSetupStatus(
          hasLanguage: false,
          hasContent: false,
          hasPlan: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-setup-card')), findsOneWidget);
    expect(
      find.byKey(const Key('learning-setup-add-language')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('learning-setup-plan')), findsNothing);
    expect(
      find.byKey(const Key('learning-setup-import-config')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('learning-setup-add-language')));
    await tester.pumpAndSettle();
    expect(find.text('/learning/data/languages'), findsOneWidget);
  });

  testWidgets('language without content prioritizes import', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithHome(
        null,
        setupStatus: const LearningSetupStatus(
          hasLanguage: true,
          hasContent: false,
          hasPlan: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-setup-import')), findsOneWidget);
    expect(find.byKey(const Key('learning-setup-ai-generate')), findsOneWidget);
    expect(
      find.byKey(const Key('learning-setup-import-config')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('learning-setup-plan')), findsNothing);

    await tester.tap(find.byKey(const Key('learning-setup-import')));
    await tester.pumpAndSettle();
    expect(find.text('/learning/data/materials/import'), findsOneWidget);
  });

  testWidgets('language and content prioritize setting the plan', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithHome(
        null,
        setupStatus: const LearningSetupStatus(
          hasLanguage: true,
          hasContent: true,
          hasPlan: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-setup-plan')), findsOneWidget);
    expect(find.byKey(const Key('learning-setup-add-language')), findsNothing);
    expect(find.byKey(const Key('learning-setup-import')), findsNothing);

    await tester.tap(find.byKey(const Key('learning-setup-plan')));
    await tester.pumpAndSettle();
    expect(find.text('/plan'), findsOneWidget);
  });

  testWidgets('partial day shows resume progress', (tester) async {
    useTallSurface(tester);
    await tester.pumpWidget(
      _screenWithHome(_sampleHomeData(completedCount: 1)),
    );
    await tester.pumpAndSettle();

    expect(find.text('继续今日任务 1/2'), findsOneWidget);
    expect(find.text('开始今日任务'), findsNothing);
    expect(find.byKey(const Key('today-task-progress')), findsOneWidget);
  });

  testWidgets('home exposes plan action without the old stats link', (
    tester,
  ) async {
    useTallSurface(tester);
    await tester.pumpWidget(_screenWithHome(_sampleHomeData(title: '用户词集')));
    await tester.pumpAndSettle();

    expect(find.text('数据管理'), findsNothing);
    expect(find.text('查看统计'), findsNothing);
    await tester.tap(find.text('调整计划'));
    await tester.pumpAndSettle();
    expect(find.text('/plan'), findsOneWidget);
  });

  test(
    'home provider rejects a selected material whose language changed',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final bus = AppDataChangeBus();
      addTearDown(bus.dispose);
      addTearDown(db.close);
      final clock = FixedLearningClock(_now);
      final library = LearningLibraryRepository(db, clock: clock);
      final pack = LearningPack(
        id: 'pack.en',
        version: 1,
        title: 'English pack',
        language: const LearningLanguage(code: 'en', name: 'English'),
        words: [
          _word(
            id: 'import.word',
            headword: 'meeting',
            questions: [
              LearningQuestion(
                id: 'import.general',
                type: LearningQuestionType.choice,
                stem: 'Choose meeting.',
                options: const ['会议', '旅行'],
                answers: const ['会议'],
              ),
              LearningQuestion(
                id: 'import.base',
                type: LearningQuestionType.fillBlank,
                formKey: 'base',
                stem: 'Write the base form: ___',
                answers: const ['meeting'],
              ),
              LearningQuestion(
                id: 'import.base.two',
                type: LearningQuestionType.dictation,
                formKey: 'base',
                stem: 'Spell the base form.',
                answers: const ['meeting'],
              ),
            ],
          ),
        ],
      );
      final preview = await library.previewContentImport(
        LearningContentFile(packs: [pack]),
      );
      await library.applyContentImport(ContentImportPlan.fromPreview(preview));
      final plan = await library.savePlan(
        languageCode: 'en',
        materialIds: const ['pack.en'],
        dailyNewCount: 10,
      );
      await db.customStatement(
        "UPDATE learning_packs SET language_code = 'ja', "
        "language_name = 'Japanese' WHERE id = 'pack.en'",
      );
      final study = _SpyStudyRepository(db, clock: clock, library: library);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appDataChangeBusProvider.overrideWithValue(bus),
          libraryRepositoryProvider.overrideWithValue(library),
          studyRepositoryProvider.overrideWithValue(study),
          learningClockProvider.overrideWithValue(clock),
          learningBootstrapProvider.overrideWith((ref) async {}),
        ],
      );
      addTearDown(container.dispose);

      final data = await container.read(learningHomeReadyProvider.future);

      expect(data, isNotNull);
      expect(data!.plan.id, plan.id);
      expect(data.materials, isEmpty);
      expect(data.overview.totalCount, 0);
      expect(data.today.items, isEmpty);
      expect(study.loadOrCreateDayCalls, 0);
      expect(study.reconcileTodayCalls, 0);
    },
  );

  test(
    'home provider does not create a queue for a material-less plan',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final bus = AppDataChangeBus();
      addTearDown(bus.dispose);
      addTearDown(db.close);
      final clock = FixedLearningClock(_now);
      final library = LearningLibraryRepository(db, clock: clock);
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
      final study = _SpyStudyRepository(db, clock: clock, library: library);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appDataChangeBusProvider.overrideWithValue(bus),
          libraryRepositoryProvider.overrideWithValue(library),
          studyRepositoryProvider.overrideWithValue(study),
          learningClockProvider.overrideWithValue(clock),
          learningBootstrapProvider.overrideWith((ref) async {}),
        ],
      );
      addTearDown(container.dispose);

      final plan = await container
          .read(libraryRepositoryProvider)
          .currentPlan();
      final data = await container.read(learningHomeReadyProvider.future);

      expect(data, isNotNull);
      expect(data!.plan.id, plan!.id);
      expect(data.plan.materialIds, isEmpty);
      expect(data.today.items, isEmpty);
      expect(study.loadOrCreateDayCalls, 0);
      expect(study.reconcileTodayCalls, 0);
      expect(await db.select(db.dailyItems).get(), isEmpty);
    },
  );

  testWidgets('config import refreshes learning setup for the home flow', (
    tester,
  ) async {
    useTallSurface(tester);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final clock = FixedLearningClock(_now);
    final library = LearningLibraryRepository(db, clock: clock);
    final service = _FakeConfigTransferService();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        libraryRepositoryProvider.overrideWithValue(library),
        learningClockProvider.overrideWithValue(clock),
        configTransferServiceProvider.overrideWithValue(service),
        learningBootstrapProvider.overrideWith((ref) async {
          await library.backfillCanonicalDefinitions();
          await ref.read(learningLanguageRepositoryProvider).seedFromLibrary();
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: LearningHomeScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('learning-setup-add-language')), findsNothing);
    expect(find.byKey(const Key('learning-setup-import')), findsOneWidget);
    expect(find.text('已添加 1 种语言'), findsOneWidget);

    final pack = LearningPack(
      id: 'import.pack',
      version: 1,
      title: 'Imported pack',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: [
        _word(
          id: 'import.word',
          headword: 'meeting',
          questions: [
            LearningQuestion(
              id: 'import.general',
              wordId: 'import.word',
              type: LearningQuestionType.choice,
              stem: 'Choose meeting.',
              options: const ['会议', '旅行'],
              answers: const ['会议'],
            ),
            LearningQuestion(
              id: 'import.base',
              wordId: 'import.word',
              type: LearningQuestionType.fillBlank,
              formKey: 'base',
              stem: 'Write the base form: ___',
              answers: const ['meeting'],
            ),
            LearningQuestion(
              id: 'import.base.two',
              wordId: 'import.word',
              type: LearningQuestionType.dictation,
              formKey: 'base',
              stem: 'Spell the base form.',
              answers: const ['meeting'],
            ),
          ],
        ),
      ],
    );
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [pack]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));

    await container.read(configTransferPostImportRefreshProvider)();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-setup-plan')), findsOneWidget);
    expect(find.text('已有 1 套资料'), findsOneWidget);
    expect(
      await container.read(learningResourceMaterialsProvider.future),
      hasLength(1),
    );
    // This fixture has no plan yet, so setup refreshes without inventing a
    // word-scope load; the UI must still advance immediately.
    expect(
      container.read(learningSetupStatusProvider).requireValue.hasContent,
      isTrue,
    );
  });
}
