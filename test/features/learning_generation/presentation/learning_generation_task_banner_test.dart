import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/learning_generation_task_banner.dart';

import '../../../support/learning_generation_background_fakes.dart';

Widget _harness(FakeLearningGenerationTaskController controller) {
  addTearDown(controller.background.dispose);
  final router = GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, __) => Scaffold(
          body: Column(
            children: [
              const LearningGenerationTaskBanner(),
              const Expanded(child: Text('首页内容')),
            ],
          ),
        ),
      ),
      GoRoute(
        path: '/learning/generate/progress',
        builder: (_, __) => const Scaffold(body: Text('任务进度页')),
      ),
      GoRoute(
        path: '/learning/generate/confirm',
        builder: (_, __) => const Scaffold(body: Text('确认页')),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      learningGenerationBackgroundEnabledProvider.overrideWithValue(true),
      learningGenerationTaskControllerProvider.overrideWith(
        (ref) => controller,
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

void main() {
  testWidgets('banner shows running progress and opens task screen', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(completedChunks: 2, totalChunks: 8),
    );
    await tester.pumpWidget(_harness(controller));

    expect(
      find.byKey(const Key('learning-generation-task-banner')),
      findsOneWidget,
    );
    expect(find.textContaining('2/8 段'), findsOneWidget);
    expect(find.textContaining('并行 2 路'), findsOneWidget);
    // Unknown word totals (no extraction yet) hide the word progress line.
    expect(find.textContaining('个词'), findsNothing);

    await tester.tap(find.byKey(const Key('learning-generation-task-banner')));
    await tester.pumpAndSettle();
    expect(find.text('任务进度页'), findsOneWidget);
  });

  testWidgets('banner shows word progress while words are known', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        completedChunks: 1,
        totalChunks: 4,
        activeChunks: 2,
        progress: const LearningGenerationTaskProgress(
          completedChunks: 1,
          totalChunks: 4,
          activeChunks: 2,
          stage: LearningGenerationStage.extracting,
          completedWords: 3,
          totalWords: 20,
        ),
      ),
    );
    await tester.pumpWidget(_harness(controller));

    expect(find.textContaining('已完成 3/20 个词'), findsOneWidget);
  });

  testWidgets('banner shows retry countdown and current chunk', (tester) async {
    final retryAt = DateTime.now().toUtc().add(const Duration(seconds: 8));
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.retryScheduled,
        completedChunks: 1,
        totalChunks: 3,
        activeChunks: 0,
        failureKind: LearningGenerationFailureKind.network,
        failedChunkIndices: const {2},
        chunkCheckpoints: [
          const GenerationChunkCheckpoint(index: 0),
          const GenerationChunkCheckpoint(index: 1),
          GenerationChunkCheckpoint(
            index: 2,
            failure: GenerationFailure(
              kind: LearningGenerationFailureKind.network,
              category: GenerationFailureCategory.networkBeforeSend,
              action: GenerationFailureAction.retryNow,
              stage: LearningGenerationStage.generating,
              chunkIndex: 2,
              requestDefinitelyNotSent: true,
            ),
            nextAutoRetryAt: retryAt,
          ),
        ],
        progress: LearningGenerationTaskProgress(
          completedChunks: 1,
          totalChunks: 3,
          activeChunks: 0,
          stage: LearningGenerationStage.generating,
          currentChunkIndex: 2,
          retryingChunks: const {2},
          nextAutoRetryAt: retryAt,
        ),
      ),
    );
    await tester.pumpWidget(_harness(controller));

    // The banner never shows a stale numeric countdown; it uses a fixed
    // waiting label instead (the detailed screen owns the ticking countdown).
    expect(find.textContaining('秒后自动重试'), findsNothing);
    expect(find.textContaining('等待自动重试'), findsWidgets);
    expect(find.textContaining('本段 3/3'), findsOneWidget);

    await tester.tap(find.byKey(const Key('learning-generation-task-banner')));
    await tester.pumpAndSettle();
    expect(find.text('任务进度页'), findsOneWidget);
  });

  testWidgets('banner shows ready state and opens confirmation', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.ready,
        completedChunks: 8,
        totalChunks: 8,
        activeChunks: 0,
      ),
    );
    await tester.pumpWidget(_harness(controller));

    expect(find.textContaining('已生成，点击确认'), findsOneWidget);

    await tester.tap(find.byKey(const Key('learning-generation-task-banner')));
    await tester.pumpAndSettle();
    expect(find.text('确认页'), findsOneWidget);
  });
}
