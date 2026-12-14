import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_library_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_stats_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/widgets/add_learning_language_dialog.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_plan_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_session_screen.dart';

final DateTime _now = DateTime.utc(2026, 10, 23, 8);

ResourceMaterialSummary _material(
  String id, {
  required String title,
  String languageCode = 'en',
  String languageName = '英语',
  int wordCount = 3,
}) {
  return ResourceMaterialSummary(
    id: id,
    title: title,
    languageCode: languageCode,
    languageName: languageName,
    wordCount: wordCount,
    questionCount: wordCount,
    isBuiltin: false,
    contentHash: 'hash-$id',
    createdAt: _now,
    updatedAt: _now,
  );
}

final LearningPlan _englishPlan = LearningPlan(
  id: 'plan.english',
  languageCode: 'en',
  materialIds: ['pack.a'],
  dailyNewCount: 10,
  createdAt: _now,
  updatedAt: _now,
);

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 2600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

GoRouter _router() {
  return GoRouter(
    initialLocation: '/plan',
    routes: [
      GoRoute(path: '/plan', builder: (_, __) => const LearningPlanScreen()),
      GoRoute(
        path: '/learning/data',
        builder: (_, state) =>
            Scaffold(body: Center(child: Text(state.uri.toString()))),
      ),
      GoRoute(
        path: '/learning/data/languages',
        builder: (_, state) =>
            Scaffold(body: Center(child: Text(state.uri.toString()))),
      ),
    ],
  );
}

Widget _screenWithPlan(
  LearningPlan? plan, {
  _FakeLearningLibraryRepository? repository,
  _FakeLearningStatsRepository? stats,
  LearningSessionController? sessionController,
}) {
  final fakeRepository = repository ?? _FakeLearningLibraryRepository(plan);
  final fakeStats = stats ?? _FakeLearningStatsRepository();
  return ProviderScope(
    overrides: [
      learningCatalogLanguagesProvider.overrideWith(
        (ref) => Stream.value(fakeRepository.catalogLanguages),
      ),
      learningMaterialsForLanguageProvider.overrideWith(
        (ref, code) => Stream.value([
          for (final material in fakeRepository.materials)
            if (material.languageCode == code) material,
        ]),
      ),
      learningCurrentPlanProvider.overrideWith((ref) => Stream.value(plan)),
      learningBootstrapProvider.overrideWith((ref) async {}),
      libraryRepositoryProvider.overrideWithValue(fakeRepository),
      learningStatsRepositoryProvider.overrideWithValue(fakeStats),
      if (sessionController != null)
        learningSessionProvider.overrideWith((ref) => sessionController),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: _router()),
  );
}

GoRouter _navigationRouter() {
  return GoRouter(
    initialLocation: '/session',
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Center(child: Text('/home'))),
      ),
      GoRoute(
        path: '/session',
        builder: (_, __) => const LearningSessionScreen(),
      ),
      GoRoute(path: '/plan', builder: (_, __) => const LearningPlanScreen()),
    ],
  );
}

Widget _screenFromNeedsMaterials(AppDatabase db) {
  return ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
      learningBootstrapProvider.overrideWith((ref) async {
        await ref
            .read(libraryRepositoryProvider)
            .backfillCanonicalDefinitions();
        await ref.read(learningLanguageRepositoryProvider).seedFromLibrary();
      }),
    ],
    child: MaterialApp.router(
      theme: buildAppTheme(),
      routerConfig: _navigationRouter(),
    ),
  );
}

Future<void> _insertMateriallessPlan(
  AppDatabase db, {
  bool withMaterial = false,
}) async {
  if (withMaterial) {
    await db
        .into(db.learningPacks)
        .insert(
          LearningPacksCompanion.insert(
            id: 'pack.navigation',
            version: 1,
            title: '导航素材',
            languageCode: 'en',
            languageName: '英语',
            contentHash: 'hash-navigation',
            createdAt: _now,
            updatedAt: _now,
          ),
        );
  }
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

bool _isChecked(WidgetTester tester, String materialId) {
  final checkbox = tester.widget<Checkbox>(
    find
        .descendant(
          of: find.byKey(Key('material-checkbox-$materialId')),
          matching: find.byType(Checkbox),
        )
        .first,
  );
  return checkbox.value ?? false;
}

void main() {
  testWidgets(
    'needsMaterials back control returns home when plan has no parent route',
    (tester) async {
      _useTallSurface(tester);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await _insertMateriallessPlan(db);

      await tester.pumpWidget(_screenFromNeedsMaterials(db));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('session-needs-materials')), findsOneWidget);

      await tester.tap(find.text('重新选择资源素材'));
      await tester.pumpAndSettle();

      expect(find.byType(LearningPlanScreen), findsOneWidget);
      final router = GoRouter.of(
        tester.element(find.byType(LearningPlanScreen)),
      );
      expect(router.canPop(), isFalse);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      expect(find.text('/home'), findsOneWidget);
      expect(router.routeInformationProvider.value.uri.path, '/home');
    },
  );

  testWidgets(
    'needsMaterials save returns home when plan has no parent route',
    (tester) async {
      _useTallSurface(tester);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      await _insertMateriallessPlan(db, withMaterial: true);

      await tester.pumpWidget(_screenFromNeedsMaterials(db));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('session-needs-materials')), findsOneWidget);

      await tester.tap(find.text('重新选择资源素材'));
      await tester.pumpAndSettle();
      expect(find.byType(LearningPlanScreen), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('material-checkbox-pack.navigation')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('save-learning-plan')));
      await tester.pumpAndSettle();

      expect(find.text('/home'), findsOneWidget);
      final router = GoRouter.of(tester.element(find.byType(Scaffold)));
      expect(router.routeInformationProvider.value.uri.path, '/home');
      final materials = await db.select(db.learningPlanMaterials).get();
      expect(materials.single.packId, 'pack.navigation');
    },
  );
  testWidgets('empty catalog shows language management entry', (tester) async {
    _useTallSurface(tester);
    final repository = _FakeLearningLibraryRepository(_englishPlan)
      ..catalogLanguages = const [];
    await tester.pumpWidget(
      _screenWithPlan(_englishPlan, repository: repository),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有学习语言'), findsOneWidget);
    expect(find.byKey(const Key('plan-manage-languages')), findsOneWidget);
  });

  testWidgets('plan screen uses a compact app bar for pushed context', (
    tester,
  ) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_screenWithPlan(_englishPlan));
    await tester.pumpAndSettle();

    final appBarFinder = find.byType(AppBar);
    expect(appBarFinder, findsOneWidget);
    final appBar = tester.widget<AppBar>(appBarFinder);
    expect((appBar.title! as Text).data, '修改学习计划');
    expect(appBar.preferredSize.height, kToolbarHeight);
    expect(find.textContaining('选择语言并勾选'), findsNothing);
    expect(find.text('修改不会清空已有学习进度。'), findsOneWidget);
  });

  testWidgets('plan editor lists resource materials without domains', (
    tester,
  ) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_screenWithPlan(_englishPlan));
    await tester.pumpAndSettle();

    expect(find.text('资源素材'), findsOneWidget);
    expect(find.text('旅行英语'), findsOneWidget);
    expect(find.text('商务英语'), findsOneWidget);
    expect(find.text('128 词'), findsOneWidget);
    expect(_isChecked(tester, 'pack.a'), isTrue);
    expect(_isChecked(tester, 'pack.b'), isFalse);
    expect(find.textContaining('领域'), findsNothing);
    expect(find.byKey(const Key('plan-domain')), findsNothing);
  });

  testWidgets('saving a plan persists the checked materials', (tester) async {
    _useTallSurface(tester);
    final repository = _FakeLearningLibraryRepository(null)
      ..catalogLanguages = const [LearningLanguage(code: 'en', name: '英语')];
    await tester.pumpWidget(_screenWithPlan(null, repository: repository));
    await tester.pumpAndSettle();

    expect(find.text('资源素材'), findsOneWidget);
    expect(find.text('旅行英语'), findsOneWidget);
    expect(find.text('商务英语'), findsOneWidget);
    await tester.tap(find.byKey(const Key('material-checkbox-pack.a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('material-checkbox-pack.b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('save-learning-plan')));
    await tester.pumpAndSettle();

    expect(repository.savedMaterialIds, ['pack.a', 'pack.b']);
    expect(repository.saveCalls, 1);
  });

  testWidgets('saving without materials is blocked with a message', (
    tester,
  ) async {
    _useTallSurface(tester);
    final repository = _FakeLearningLibraryRepository(null)
      ..catalogLanguages = const [LearningLanguage(code: 'en', name: '英语')];
    await tester.pumpWidget(_screenWithPlan(null, repository: repository));
    await tester.pumpAndSettle();

    expect(find.text('至少选择一份资源素材'), findsOneWidget);
    final saveButton = tester.widget<FilledButton>(
      find.byKey(const Key('save-learning-plan')),
    );
    expect(saveButton.onPressed, isNull);
    expect(repository.saveCalls, 0);
  });

  testWidgets('switching language clears material selections', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_screenWithPlan(_englishPlan));
    await tester.pumpAndSettle();

    expect(_isChecked(tester, 'pack.a'), isTrue);
    await tester.tap(find.byKey(const Key('plan-language')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('日语').last);
    await tester.pumpAndSettle();

    expect(find.text('日语素材'), findsOneWidget);
    expect(find.text('旅行英语'), findsNothing);
    expect(find.byKey(const Key('material-checkbox-pack.a')), findsNothing);
    final saveButton = tester.widget<FilledButton>(
      find.byKey(const Key('save-learning-plan')),
    );
    expect(saveButton.onPressed, isNull);
  });

  testWidgets('a language without materials routes to the data page', (
    tester,
  ) async {
    _useTallSurface(tester);
    final repository = _FakeLearningLibraryRepository(null)
      ..catalogLanguages = const [LearningLanguage(code: 'en', name: '英语')]
      ..materials = [
        _material(
          'pack.ja',
          title: '日语素材',
          languageCode: 'ja',
          languageName: '日语',
        ),
      ];
    await tester.pumpWidget(_screenWithPlan(null, repository: repository));
    await tester.pumpAndSettle();

    expect(find.text('先添加资源素材'), findsOneWidget);
    await tester.tap(find.byKey(const Key('material-add-material')));
    await tester.pumpAndSettle();

    expect(find.text('/learning/data'), findsOneWidget);
  });

  testWidgets('saving keeps the existing plan id and appends materials', (
    tester,
  ) async {
    _useTallSurface(tester);
    final repository = _FakeLearningLibraryRepository(_englishPlan);
    await tester.pumpWidget(
      _screenWithPlan(_englishPlan, repository: repository),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('material-checkbox-pack.b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('save-learning-plan')));
    await tester.pumpAndSettle();

    expect(repository.savedPlan, isNotNull);
    expect(repository.savedPlan!.id, _englishPlan.id);
    expect(repository.savedPlan!.languageCode, 'en');
    expect(repository.savedPlan!.materialIds, ['pack.a', 'pack.b']);
  });

  testWidgets('plan screen keeps the daily new count field', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_screenWithPlan(_englishPlan));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('daily-new-count')), findsOneWidget);
    expect(find.text('保存计划'), findsOneWidget);
  });

  testWidgets('selected materials drive the scope preview', (tester) async {
    _useTallSurface(tester);
    await tester.pumpWidget(_screenWithPlan(_englishPlan));
    await tester.pumpAndSettle();

    expect(find.text('3 个匹配单词'), findsOneWidget);
    expect(find.text('1 个待复习'), findsOneWidget);
  });

  testWidgets(
    'language dialog write does not invalidate learning catalog providers',
    (tester) async {
      _useTallSurface(tester);
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      var homeRebuilds = 0;
      var bootstrapRebuilds = 0;
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
          learningBootstrapProvider.overrideWith((ref) async {
            bootstrapRebuilds++;
          }),
          learningHomeProvider.overrideWith((ref) {
            homeRebuilds++;
            return AsyncValue<LearningHomeData?>.data(null);
          }),
        ],
      );
      addTearDown(container.dispose);

      final languageEvents = <List<LearningLanguage>>[];
      container.listen(learningCatalogLanguagesProvider, (_, next) {
        if (next.hasValue) {
          languageEvents.add(next.requireValue);
        }
      }, fireImmediately: true);

      LearningLanguage? added;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                return Scaffold(
                  body: Center(
                    child: TextButton(
                      onPressed: () async {
                        added = await showAddLearningLanguageDialog(
                          context,
                          ref,
                        );
                      },
                      child: const Text('open-add-language-dialog'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final baselineHomeRebuilds = homeRebuilds;
      final baselineBootstrapRebuilds = bootstrapRebuilds;

      await tester.tap(find.text('open-add-language-dialog'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();

      expect(added?.code, 'en');
      // The language write must not invalidate learning read-model providers.
      expect(homeRebuilds, baselineHomeRebuilds);
      expect(bootstrapRebuilds, baselineBootstrapRebuilds);
      // The catalog list updates through its table-driven stream instead.
      final streamedCodes = languageEvents.last.map((l) => l.code);
      expect(streamedCodes, contains('en'));
    },
  );
  test('save rejects materials that belong to another language', () async {
    final repository = _FakeLearningLibraryRepository(_englishPlan)
      ..materials = [
        _material('pack.a', title: '旅行英语'),
        _material(
          'pack.foreign',
          title: '日本語',
          languageCode: 'ja',
          languageName: '日语',
        ),
      ];
    final controller = LearningPlanEditorController(
      library: repository,
      initialPlan: _englishPlan,
    );
    addTearDown(controller.dispose);

    controller.toggleMaterial('pack.foreign');
    final saved = await controller.save(dailyNewCount: 10);

    expect(saved, isNull);
    expect(controller.state.materialError, '所选资源素材不属于当前语言');
    expect(repository.saveCalls, 0);
  });
}

class _FakeLearningLibraryRepository implements LearningLibraryRepository {
  _FakeLearningLibraryRepository(this.plan);

  LearningPlan? plan;
  LearningPlan? savedPlan;
  int saveCalls = 0;

  List<String> get savedMaterialIds => savedPlan?.materialIds ?? const [];

  List<LearningLanguage> catalogLanguages = const [
    LearningLanguage(code: 'en', name: '英语'),
    LearningLanguage(code: 'ja', name: '日语'),
  ];

  List<ResourceMaterialSummary> materials = [
    ResourceMaterialSummary(
      id: 'pack.a',
      title: '旅行英语',
      languageCode: 'en',
      languageName: '英语',
      wordCount: 128,
      questionCount: 64,
      isBuiltin: false,
      contentHash: 'hash-a',
      createdAt: _now,
      updatedAt: _now,
    ),
    ResourceMaterialSummary(
      id: 'pack.b',
      title: '商务英语',
      languageCode: 'en',
      languageName: '英语',
      wordCount: 96,
      questionCount: 48,
      isBuiltin: false,
      contentHash: 'hash-b',
      createdAt: _now,
      updatedAt: _now,
    ),
    ResourceMaterialSummary(
      id: 'pack.ja',
      title: '日语素材',
      languageCode: 'ja',
      languageName: '日语',
      wordCount: 40,
      questionCount: 20,
      isBuiltin: false,
      contentHash: 'hash-ja',
      createdAt: _now,
      updatedAt: _now,
    ),
  ];

  @override
  Future<List<ResourceMaterialSummary>> listResourceMaterials() async =>
      materials;

  @override
  Future<LearningPlan?> currentPlan() async => plan;

  @override
  Future<LearningPlan> savePlan({
    required String languageCode,
    required List<String> materialIds,
    required int dailyNewCount,
  }) async {
    saveCalls++;
    final current = plan;
    final updated = LearningPlan(
      id: current?.id ?? 'plan.new',
      languageCode: languageCode,
      materialIds: materialIds,
      dailyNewCount: dailyNewCount,
      createdAt: current?.createdAt ?? _now,
      updatedAt: _now.add(Duration(minutes: saveCalls)),
    );
    plan = updated;
    savedPlan = updated;
    return updated;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLearningStatsRepository implements LearningStatsRepository {
  const _FakeLearningStatsRepository();

  static const int totalCount = 3;
  static const int dueCount = 1;

  LearningOverview _overview() {
    return const LearningOverview(
      totalCount: totalCount,
      learnedCount: 0,
      masteredCount: 0,
      dueCount: dueCount,
      completedDayCount: 0,
    );
  }

  @override
  Future<LearningOverview> overviewForPlan(LearningPlan plan) async {
    return _overview();
  }

  @override
  Stream<LearningOverview> watchOverview(LearningPlan plan) {
    return Stream.value(_overview());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
