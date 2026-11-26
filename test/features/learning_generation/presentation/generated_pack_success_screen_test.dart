import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide VoiceProfile, ConversationRole;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_import_summary.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/generated_pack_success_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_fakes.dart';

LearningWord _word(int index) {
  return LearningWord(
    id: 'w.$index',
    headword: 'word$index',
    definitions: ['word$index 的第一条释义'],
    senseKey: 'sense-w.$index',
    forms: [LearningForm(key: 'base', text: 'word$index')],
    questions: [
      LearningQuestion(
        id: 'q.w.$index.0',
        type: LearningQuestionType.choice,
        stem: '选择 word$index 的正确释义',
        answers: const ['正确释义'],
      ),
      LearningQuestion(
        id: 'q.w.$index.1',
        type: LearningQuestionType.choice,
        stem: '选择 word$index 的第二条释义',
        answers: const ['第二条释义'],
      ),
      LearningQuestion(
        id: 'q.w.$index.2',
        type: LearningQuestionType.choice,
        stem: '选择 word$index 的第三条释义',
        answers: const ['第三条释义'],
      ),
    ],
  );
}

LearningPack packWithWords(int count) {
  return LearningPack(
    id: 'pack.generated',
    version: 1,
    title: '旅行资料包',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [for (var index = 0; index < count; index++) _word(index)],
  );
}

LearningPlan planFor([List<String> materialIds = const ['pack.generated']]) {
  return LearningPlan(
    id: 'plan.1',
    languageCode: 'en',
    materialIds: materialIds,
    dailyNewCount: 10,
    createdAt: DateTime.utc(2026, 10, 27),
    updatedAt: DateTime.utc(2026, 10, 27),
  );
}

class _FakeSuccessController extends LearningGenerationController {
  _FakeSuccessController(AppDatabase database)
    : super(
        service: LearningGenerationService(
          reader: FakeLearningMaterialReader(
            extracted: fakeExtractedMaterial('source'),
          ),
          chunker: const LearningMaterialChunker(),
          generator: FakeLearningMaterialGenerator(),
          merger: GeneratedPackMerger(
            library: FakeLearningLibraryRepository(database),
          ),
          uuid: SequentialUuid(),
          clock: FixedLearningClock(DateTime.utc(2026, 10, 27)),
        ),
        library: FakeLearningLibraryRepository(database),
        onLibraryChanged: () {},
      );

  int discardCalls = 0;

  @override
  Future<void> discard() async {
    discardCalls++;
  }
}

// ignore: library_private_types_in_public_api
Future<_FakeSuccessController> pumpSuccessScreen(
  WidgetTester tester,
  LearningPlan? plan, {
  int wordCount = 1,
  int skippedWordCount = 0,
  Map<String, PackConflictChoice> conflictChoices = const {},
}) async {
  final pack = packWithWords(wordCount);
  final database = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(database.close);
  final controller = _FakeSuccessController(database);
  controller.state = LearningGenerationState(
    phase: LearningGenerationPhase.success,
    draft: LearningGenerationDraft(
      source: fakeExtractedMaterial(''),
      chunks: const [],
      reviewedChunks: const [],
      file: LearningContentFile(packs: [pack]),
      notices: const [],
      wordChunkIndex: const {},
      reviewChangedCount: 0,
      skippedWords: [
        for (var index = 0; index < skippedWordCount; index++)
          SkippedGeneratedWord(
            headword: 'gap$index',
            chunkIndex: 0,
            stage: LearningGenerationStage.generating,
            reason: WordSkipReason.coreInvalid,
          ),
      ],
    ),
    importSummary: GeneratedPackImportSummary.fromPack(pack, plan),
    importConflictChoices: conflictChoices,
  );
  final router = GoRouter(
    initialLocation: '/learning/generate/success',
    routes: [
      GoRoute(
        path: '/learning/generate/success',
        builder: (_, __) => const GeneratedPackSuccessScreen(),
      ),
      GoRoute(
        path: '/learning/generate',
        builder: (_, __) => const Scaffold(body: Text('来源页')),
      ),
      GoRoute(
        path: '/session',
        builder: (_, __) => const Scaffold(body: Text('学习页')),
      ),
      GoRoute(
        path: '/learning/data',
        builder: (_, __) => const Scaffold(body: Text('资料页')),
      ),
      GoRoute(
        path: '/plan',
        builder: (_, __) => const Scaffold(body: Text('计划页')),
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        learningGenerationControllerProvider.overrideWith((ref) => controller),
        learningCurrentPlanProvider.overrideWith((ref) => Stream.value(plan)),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    ),
  );
  await tester.pump();
  return controller;
}

_FakeSuccessController _controllerOf(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(Scaffold).first),
  );
  return container.read(learningGenerationControllerProvider.notifier)
      as _FakeSuccessController;
}

void main() {
  testWidgets('success reports skipped words without changing import counts', (
    tester,
  ) async {
    await pumpSuccessScreen(
      tester,
      planFor(),
      wordCount: 2,
      skippedWordCount: 2,
    );

    expect(find.text('本次生成跳过 2 个词'), findsOneWidget);
    expect(find.text('2 个词 · 6 道题'), findsOneWidget);
    expect(find.byKey(const Key('retry-skipped-words')), findsNothing);
    expect(find.textContaining('gap0'), findsNothing);
  });

  testWidgets('success omits the skipped note when every word was generated', (
    tester,
  ) async {
    await pumpSuccessScreen(tester, planFor(), wordCount: 2);

    expect(find.textContaining('跳过'), findsNothing);
  });

  testWidgets('import success shows next step and does not auto-navigate', (
    tester,
  ) async {
    final plan = planFor();
    await pumpSuccessScreen(tester, plan);
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('资源素材已添加'), findsOneWidget);
    expect(find.text('开始/继续今日学习'), findsOneWidget);
    expect(find.text('来源页'), findsNothing);
  });

  testWidgets('shows counts and the resolved conflict summary', (tester) async {
    final plan = planFor();
    await pumpSuccessScreen(
      tester,
      plan,
      conflictChoices: {'pack.generated': PackConflictChoice.replace},
    );

    expect(find.text('1 个词 · 3 道题'), findsOneWidget);
    expect(find.textContaining('冲突处理'), findsOneWidget);
    expect(find.textContaining('替换 1'), findsOneWidget);
  });

  testWidgets('unselected material shows no coverage', (tester) async {
    await pumpSuccessScreen(tester, planFor(['pack.other']), wordCount: 2);

    expect(find.text('当前计划未覆盖这些内容'), findsOneWidget);
    expect(find.text('开始/继续今日学习'), findsNothing);
    expect(find.text('调整计划'), findsOneWidget);
  });

  testWidgets('no plan offers to set one up', (tester) async {
    await pumpSuccessScreen(tester, null, wordCount: 2);

    expect(find.text('尚未设置学习计划'), findsOneWidget);
    expect(find.text('设置学习计划'), findsOneWidget);
    expect(find.text('调整计划'), findsNothing);
    expect(find.text('开始/继续今日学习'), findsNothing);
  });

  testWidgets('shows the source file and the material entry', (tester) async {
    await pumpSuccessScreen(tester, planFor());

    expect(find.text('资源素材已添加'), findsOneWidget);
    expect(find.textContaining('notes.txt'), findsOneWidget);
    expect(find.text('生成完成'), findsOneWidget);
    expect(find.text('查看资源素材'), findsOneWidget);

    await tester.tap(find.text('查看资源素材'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).discardCalls, 1);
    expect(find.text('资料页'), findsOneWidget);
  });

  testWidgets('a null import summary still offers next steps', (tester) async {
    final pack = packWithWords(1);
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _FakeSuccessController(database);
    controller.state = LearningGenerationState(
      phase: LearningGenerationPhase.success,
      draft: LearningGenerationDraft(
        source: fakeExtractedMaterial(''),
        chunks: const [],
        reviewedChunks: const [],
        file: LearningContentFile(packs: [pack]),
        notices: const [],
        wordChunkIndex: const {},
        reviewChangedCount: 0,
      ),
      importSummary: null,
    );
    final router = GoRouter(
      initialLocation: '/learning/generate/success',
      routes: [
        GoRoute(
          path: '/learning/generate/success',
          builder: (_, __) => const GeneratedPackSuccessScreen(),
        ),
        GoRoute(
          path: '/learning/generate',
          builder: (_, __) => const Scaffold(body: Text('来源页')),
        ),
        GoRoute(
          path: '/learning/data',
          builder: (_, __) => const Scaffold(body: Text('资料页')),
        ),
        GoRoute(
          path: '/session',
          builder: (_, __) => const Scaffold(body: Text('学习页')),
        ),
        GoRoute(
          path: '/plan',
          builder: (_, __) => const Scaffold(body: Text('计划页')),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningGenerationControllerProvider.overrideWith(
            (ref) => controller,
          ),
          learningCurrentPlanProvider.overrideWith(
            (ref) => Stream.value(planFor()),
          ),
        ],
        child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
      ),
    );
    await tester.pump();

    expect(find.text('1 个词 · 3 道题'), findsOneWidget);
    expect(find.text('开始/继续今日学习'), findsOneWidget);
    expect(find.text('查看资源素材'), findsOneWidget);
  });

  testWidgets('starting to learn leaves the success screen and discards', (
    tester,
  ) async {
    await pumpSuccessScreen(tester, planFor());

    await tester.tap(find.text('开始/继续今日学习'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).discardCalls, 1);
    expect(find.text('学习页'), findsOneWidget);
  });

  testWidgets('adjusting the plan leaves the success screen and discards', (
    tester,
  ) async {
    await pumpSuccessScreen(tester, planFor(['pack.other']), wordCount: 2);

    await tester.tap(find.text('调整计划'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).discardCalls, 1);
    expect(find.text('计划页'), findsOneWidget);
  });

  testWidgets('leaving through back discards the draft', (tester) async {
    await pumpSuccessScreen(tester, planFor());

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(_controllerOf(tester).discardCalls, 1);
    expect(find.text('来源页'), findsOneWidget);
  });
}
