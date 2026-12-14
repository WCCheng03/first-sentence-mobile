import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_home_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_data_screen.dart';

import '../../../support/harness.dart';
import '../../../support/learning_generation_background_fakes.dart';

final DateTime _now = DateTime.utc(2026, 11, 3, 8);

ResourceMaterialSummary _summary(
  String id,
  String title, {
  bool isBuiltin = false,
  String languageCode = 'en',
  String languageName = '英语',
}) {
  return ResourceMaterialSummary(
    id: id,
    title: title,
    languageCode: languageCode,
    languageName: languageName,
    wordCount: 1,
    questionCount: 3,
    isBuiltin: isBuiltin,
    contentHash: 'hash-$id',
    createdAt: _now,
    updatedAt: _now,
  );
}

LearningPlan _plan([List<String> materialIds = const ['local.pack']]) {
  return LearningPlan(
    id: 'plan.local',
    languageCode: 'en',
    materialIds: materialIds,
    dailyNewCount: 10,
    createdAt: _now,
    updatedAt: _now,
  );
}

typedef _Harness = ({
  Widget widget,
  AppDatabase database,
  _RecordingLibraryRepository repository,
  FakeLearningGenerationTaskController? taskController,
});

_Harness _screen({
  List<ResourceMaterialSummary> packs = const [],
  LearningPlan? currentPlan,
  FakeLearningGenerationTaskController? taskController,
  SourceDeletionImpact deletionImpact = const SourceDeletionImpact(
    sourceCount: 1,
    otherSourceCount: 0,
    canonicalWordCount: 1,
    sharedWordCount: 0,
    exclusiveWordCount: 1,
    hasCurrentPlan: false,
    matchingWordCount: 0,
    matchingWordsRetained: 0,
    matchingWordsRemoved: 0,
  ),
}) {
  final database = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(database.close);
  final repository = _RecordingLibraryRepository(
    database,
    deletionImpact: deletionImpact,
  );
  if (taskController != null) {
    addTearDown(taskController.background.dispose);
  }

  final router = GoRouter(
    initialLocation: '/learning/data',
    routes: [
      GoRoute(
        path: '/learning/data',
        builder: (_, __) => const LearningDataScreen(),
      ),
      GoRoute(
        path: '/learning/transfer/export',
        builder: (_, __) => const Scaffold(
          body: Center(child: Text('/learning/transfer/export')),
        ),
      ),
      GoRoute(
        path: '/learning/transfer/import',
        builder: (_, __) => const Scaffold(
          body: Center(child: Text('/learning/transfer/import')),
        ),
      ),
      GoRoute(
        path: '/learning/data/materials/import',
        builder: (_, __) => const Scaffold(
          body: Center(child: Text('/learning/data/materials/import')),
        ),
      ),
      GoRoute(
        path: '/learning/generate',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('/learning/generate'))),
      ),
      GoRoute(
        path: '/plan',
        builder: (_, __) => const Scaffold(body: Center(child: Text('/plan'))),
      ),
    ],
  );

  final widget = ProviderScope(
    overrides: [
      appDatabaseProvider.overrideWithValue(database),
      libraryRepositoryProvider.overrideWithValue(repository),
      learningResourceMaterialsProvider.overrideWith(
        (ref) => Stream.value(packs),
      ),
      learningCurrentPlanProvider.overrideWith(
        (ref) => Stream.value(currentPlan),
      ),
      learningGenerationBackgroundEnabledProvider.overrideWithValue(
        taskController != null,
      ),
      if (taskController != null)
        learningGenerationTaskControllerProvider.overrideWith(
          (ref) => taskController,
        ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );

  return (
    widget: widget,
    database: database,
    repository: repository,
    taskController: taskController,
  );
}

LearningPack _pack({String id = 'material.keep'}) {
  return LearningPack(
    id: id,
    version: 1,
    title: '保留资料',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [
      LearningWord(
        id: 'bank',
        headword: 'bank',
        senseKey: 'bank',
        definitions: const ['银行'],
        forms: const [LearningForm(key: 'base', text: 'bank')],
        questions: const [
          LearningQuestion(
            id: 'bank.choice',
            type: LearningQuestionType.choice,
            stem: '选择 bank 的释义',
            options: ['银行', '河岸'],
            answers: ['银行'],
          ),
          LearningQuestion(
            id: 'bank.base.fill',
            type: LearningQuestionType.fillBlank,
            stem: '填写 ___',
            formKey: 'base',
            answers: ['bank'],
          ),
          LearningQuestion(
            id: 'bank.base.spell',
            type: LearningQuestionType.dictation,
            stem: '拼写 bank',
            formKey: 'base',
            answers: ['bank'],
          ),
        ],
      ),
    ],
  );
}

void main() {
  testWidgets('shows external badge and missing-file prompt', (tester) async {
    final summary = ResourceMaterialSummary(
      id: 'ext.pack',
      title: '外部词库',
      languageCode: 'en',
      languageName: '英语',
      wordCount: 153,
      questionCount: 459,
      isBuiltin: false,
      contentHash: 'hash-ext',
      createdAt: _now,
      updatedAt: _now,
      isExternal: true,
      externalFileMissing: true,
      materializedWordCount: 4,
    );
    final harness = _screen(packs: [summary]);
    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    expect(find.textContaining('文件缺失，请重新导入'), findsOneWidget);
    expect(find.textContaining('外部词库'), findsWidgets);
    expect(find.textContaining('已物化 4 个词'), findsOneWidget);
  });

  testWidgets('shows resource materials and both add actions', (tester) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('local.pack', '本地资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    expect(find.text('资源素材'), findsNothing);
    expect(find.text('添加资源素材'), findsOneWidget);
    expect(find.text('学习资料'), findsNothing);
    expect(find.textContaining('管理本机资源素材与配置迁移'), findsNothing);
    expect(find.textContaining('管理已安装的资源素材'), findsNothing);
    expect(find.textContaining('统一迁移资源素材'), findsNothing);

    await tester.tap(find.byKey(const Key('add-resource-material')));
    await tester.pumpAndSettle();

    expect(find.text('导入学习资料'), findsOneWidget);
    expect(find.text('AI 生成学习资料'), findsOneWidget);
  });

  testWidgets('opens the resource material import screen', (tester) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('local.pack', '本地资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-resource-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-resource-material')));
    await tester.pumpAndSettle();

    expect(find.text('/learning/data/materials/import'), findsOneWidget);
  });

  testWidgets('material rows show metadata and allow deleting builtins', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = _screen(
      packs: [
        _summary('builtin.pack', '内置资料', isBuiltin: true),
        _summary('local.pack', '本地资料', languageName: '日语'),
      ],
    );

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    expect(find.text('内置资料'), findsOneWidget);
    expect(find.text('本地资料'), findsOneWidget);
    expect(find.text('英语 · 1 个词 · 3 道题'), findsOneWidget);
    expect(find.text('日语 · 1 个词 · 3 道题'), findsOneWidget);
    expect(
      find.byKey(const Key('delete-data-pack-builtin.pack')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('delete-data-pack-local.pack')),
      findsOneWidget,
    );
  });
  testWidgets('shows restore action after a builtin was dismissed', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = _screen();
    await harness.database
        .into(harness.database.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: bundledResourceDismissedKey(bundledPepGrade3UpperPackId),
            value: const Value('done'),
            updatedAt: Value(_now),
          ),
        );

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('restore-builtin-materials')), findsOneWidget);
  });

  testWidgets('shows next plan action when packs exist without a plan', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('next.pack', '下一套资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-data-next-plan')), findsOneWidget);
    await tester.tap(find.byKey(const Key('learning-data-next-plan')));
    await tester.pumpAndSettle();
    expect(find.text('/plan'), findsOneWidget);
  });

  testWidgets('hides next plan action when a plan exists', (tester) async {
    useTallSurface(tester);
    final harness = _screen(
      packs: [_summary('next.pack', '下一套资料')],
      currentPlan: _plan(),
    );

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('learning-data-next-plan')), findsNothing);
  });

  testWidgets('shows only unified transfer entries for migration', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('local.pack', '本地资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('export-config-entry')), findsOneWidget);
    expect(find.byKey(const Key('import-config-entry')), findsOneWidget);
    expect(find.text('导出配置'), findsOneWidget);
    expect(find.text('导入配置'), findsOneWidget);

    expect(find.byKey(const Key('import-learning-content')), findsNothing);
    expect(
      find.byKey(const Key('export-selected-learning-content')),
      findsNothing,
    );
    expect(find.byKey(const Key('export-all-config')), findsNothing);
    expect(find.text('导入学习资料 JSON'), findsNothing);
    expect(find.text('导出所选学习资料 JSON'), findsNothing);
    expect(find.text('完整学习备份'), findsNothing);
    expect(find.text('恢复完整备份'), findsNothing);
    expect(find.text('对话角色配置'), findsNothing);
    expect(find.text('全部配置'), findsNothing);
  });

  testWidgets('opens unified export entry', (tester) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('local.pack', '本地资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('export-config-entry')));
    await tester.pumpAndSettle();

    expect(find.text('/learning/transfer/export'), findsOneWidget);
  });

  testWidgets('opens unified import entry', (tester) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('local.pack', '本地资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('import-config-entry')));
    await tester.pumpAndSettle();

    expect(find.text('/learning/transfer/import'), findsOneWidget);
  });

  testWidgets('deletes a local learning pack after confirmation', (
    tester,
  ) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('pack.delete', '待删资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('delete-data-pack-pack.delete')));
    await tester.pumpAndSettle();
    expect(find.text('删除“待删资料”？'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect(harness.repository.deletedPackIds, ['pack.delete']);
    expect(find.text('资源素材已删除'), findsOneWidget);
  });

  testWidgets('opens the AI generation entry', (tester) async {
    useTallSurface(tester);
    final harness = _screen(packs: [_summary('local.pack', '本地资料')]);

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('add-resource-material')));
    await tester.pumpAndSettle();
    expect(find.text('AI 生成学习资料'), findsOneWidget);
    await tester.tap(find.byKey(const Key('generate-learning-content')));
    await tester.pumpAndSettle();

    expect(find.text('/learning/generate'), findsOneWidget);
  });

  testWidgets('active generation disables a second AI generation task', (
    tester,
  ) async {
    useTallSurface(tester);
    final taskController = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(),
    );
    final harness = _screen(
      packs: [_summary('local.pack', '本地资料')],
      taskController: taskController,
    );

    await tester.pumpWidget(harness.widget);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('add-resource-material')));
    await tester.pumpAndSettle();
    expect(find.text('已有生成任务'), findsOneWidget);
    final button = tester.widget<ListTile>(
      find.byKey(const Key('generate-learning-content')),
    );
    expect(button.onTap, isNull);
    expect(
      find.byKey(const Key('learning-generation-task-banner')),
      findsOneWidget,
    );
  });

  testWidgets('deleting the last material empties the plan and keeps history', (
    tester,
  ) async {
    useTallSurface(tester);
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final repository = LearningLibraryRepository(database);
    final pack = _pack();
    await repository.applyContentImport(
      ContentImportPlan.unchecked(LearningContentFile(packs: [pack])),
    );
    final plan = await repository.savePlan(
      languageCode: 'en',
      materialIds: [pack.id],
      dailyNewCount: 10,
    );
    final key = canonicalWordKey(
      languageCode: 'en',
      headword: 'bank',
      senseKey: 'bank',
    );
    await database
        .into(database.reviewEvents)
        .insert(
          ReviewEventRow(
            id: 'review.one',
            planId: plan.id,
            canonicalWordKey: key,
            rating: 'Good',
            reviewedAt: _now,
            algorithmVersion: 'fsrs-2.0.1',
            elapsedDays: 0,
            scheduledDays: 1,
            stability: 2.5,
            difficulty: 4.2,
            cardPhase: 'review',
            reps: 1,
            lapses: 0,
            totalReviews: 1,
          ),
        );
    await database
        .into(database.attempts)
        .insert(
          AttemptRow(
            id: 'attempt.one',
            planId: plan.id,
            canonicalWordKey: key,
            canonicalQuestionKey: 'bank.choice',
            answeredAt: _now,
            answerJson: '{"text":"银行"}',
            correct: true,
          ),
        );

    final router = GoRouter(
      initialLocation: '/learning/data',
      routes: [
        GoRoute(
          path: '/learning/data',
          builder: (_, __) => const LearningDataScreen(),
        ),
        GoRoute(path: '/home', builder: (_, __) => const LearningHomeScreen()),
        GoRoute(
          path: '/plan',
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('/plan'))),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          libraryRepositoryProvider.overrideWithValue(repository),
          learningBootstrapProvider.overrideWith((ref) async {}),
        ],
        child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LearningDataScreen)),
    );
    container.read(learningSessionProvider.notifier);

    await tester.tap(find.byKey(const Key('delete-data-pack-material.keep')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();

    expect((await repository.currentPlan())!.materialIds, isEmpty);
    // The session screen re-enters with ensureCurrentContext instead of any
    // manual learning invalidation after the deletion.
    await container
        .read(learningSessionProvider.notifier)
        .ensureCurrentContext();
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.needsMaterials,
    );
    expect(await database.select(database.reviewEvents).get(), hasLength(1));
    expect(await database.select(database.attempts).get(), hasLength(1));

    router.go('/home');
    await tester.pumpAndSettle();
    expect(find.text('当前计划需要重新选择资源素材'), findsOneWidget);
  });
}

class _RecordingLibraryRepository extends LearningLibraryRepository {
  _RecordingLibraryRepository(super._database, {required this.deletionImpact});

  final SourceDeletionImpact deletionImpact;
  final List<String> deletedPackIds = [];

  @override
  Future<SourceDeletionImpact> sourceDeletionImpact(String packId) async {
    return deletionImpact;
  }

  @override
  Future<void> deleteSource(String packId) async {
    deletedPackIds.add(packId);
  }
}
