import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_generation_task_progress_screen.dart';

import '../../../support/learning_generation_background_fakes.dart';

Widget _harness(FakeLearningGenerationTaskController controller) {
  addTearDown(controller.background.dispose);
  final router = GoRouter(
    initialLocation: '/learning/generate/progress',
    routes: [
      GoRoute(
        path: '/learning/generate/progress',
        builder: (_, __) => const LearningGenerationTaskProgressScreen(),
      ),
      GoRoute(
        path: '/learning/generate/confirm',
        builder: (_, __) => const Scaffold(body: Text('确认页')),
      ),
      GoRoute(
        path: '/learning/data',
        builder: (_, __) => const Scaffold(body: Text('数据管理页')),
      ),
      GoRoute(
        path: '/local-ai/settings',
        builder: (_, __) => const Scaffold(body: Text('AI 设置页')),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      learningGenerationTaskControllerProvider.overrideWith(
        (ref) => controller,
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

GenerationFailure _networkBeforeSendFailure() {
  return GenerationFailure(
    kind: LearningGenerationFailureKind.network,
    category: GenerationFailureCategory.networkBeforeSend,
    action: GenerationFailureAction.retryNow,
    stage: LearningGenerationStage.generating,
    chunkIndex: 0,
    requestDefinitelyNotSent: true,
  );
}

GenerationFailure _networkUncertainFailure() {
  return GenerationFailure(
    kind: LearningGenerationFailureKind.network,
    category: GenerationFailureCategory.networkUncertain,
    action: GenerationFailureAction.retryNow,
    stage: LearningGenerationStage.generating,
    chunkIndex: 0,
  );
}

LearningGenerationTaskSnapshot _retryScheduledSnapshot() {
  final retryAt = DateTime.now().toUtc().add(const Duration(seconds: 8));
  return fakeTaskSnapshot(
    phase: LearningGenerationTaskPhase.retryScheduled,
    completedChunks: 0,
    totalChunks: 1,
    activeChunks: 0,
    failureKind: LearningGenerationFailureKind.network,
    failedChunkIndices: const {0},
    retryPolicy: const GenerationRetryPolicy(),
    chunkCheckpoints: [
      GenerationChunkCheckpoint(
        index: 0,
        networkAutoRetriesUsed: 1,
        failure: _networkBeforeSendFailure(),
        nextAutoRetryAt: retryAt,
      ),
    ],
    progress: LearningGenerationTaskProgress(
      completedChunks: 0,
      totalChunks: 1,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      currentChunkIndex: 0,
      retryingChunks: const {0},
      nextAutoRetryAt: retryAt,
    ),
  );
}

LearningGenerationTaskSnapshot _uncertainNetworkPausedSnapshot() {
  return fakeTaskSnapshot(
    phase: LearningGenerationTaskPhase.paused,
    completedChunks: 1,
    totalChunks: 2,
    activeChunks: 0,
    failureKind: LearningGenerationFailureKind.network,
    failedChunkIndices: const {1},
    chunkCheckpoints: [
      GenerationChunkCheckpoint(index: 0),
      GenerationChunkCheckpoint(index: 1, failure: _networkUncertainFailure()),
    ],
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      currentChunkIndex: 1,
    ),
  );
}

LearningGenerationTaskSnapshot _belowGateSnapshot() {
  return fakeTaskSnapshot(
    phase: LearningGenerationTaskPhase.paused,
    completedChunks: 5,
    totalChunks: 8,
    activeChunks: 0,
    failureKind: LearningGenerationFailureKind.insufficientGeneratedWords,
    progress: const LearningGenerationTaskProgress(
      completedChunks: 5,
      totalChunks: 8,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      completedWords: 7,
      totalWords: 10,
    ),
  ).copyWith(
    skippedWords: const [
      SkippedGeneratedWord(
        headword: 'commute',
        chunkIndex: 1,
        stage: LearningGenerationStage.generating,
        reason: WordSkipReason.questionCoverageInvalid,
      ),
      SkippedGeneratedWord(
        headword: 'reservation',
        chunkIndex: 2,
        stage: LearningGenerationStage.generating,
        reason: WordSkipReason.coreInvalid,
      ),
    ],
    skippedChunks: const [
      SkippedGeneratedChunk(
        chunkIndex: 3,
        stage: LearningGenerationStage.extracting,
        reason: defaultSkippedChunkReason,
      ),
    ],
  );
}

void main() {
  testWidgets('task progress screen shows parallel active count and cancels', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        completedChunks: 3,
        totalChunks: 9,
        activeChunks: 2,
      ),
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.text('正在后台生成学习资料'), findsOneWidget);
    expect(find.text('已完成 3/9 段'), findsOneWidget);
    expect(find.text('并行处理 2 段'), findsOneWidget);
    expect(find.textContaining('可以离开此页'), findsOneWidget);
    expect(find.textContaining('原文、分段和模型草稿'), findsNothing);

    await tester.tap(find.text('取消任务'));
    await tester.pumpAndSettle();
    // Destructive cancel stays in-app and behind an explicit confirmation.
    expect(find.text('取消生成任务？'), findsOneWidget);
    expect(controller.cancelCalls, 0);

    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();
    expect(controller.cancelCalls, 1);
    expect(find.text('数据管理页'), findsOneWidget);
  });

  testWidgets('retry scheduled shows countdown and stop action', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: _retryScheduledSnapshot(),
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.textContaining('网络中断'), findsOneWidget);
    expect(find.textContaining('本段 1/1'), findsOneWidget);
    expect(find.textContaining('秒后自动重试'), findsOneWidget);
    expect(find.textContaining('自动重试 1/1'), findsOneWidget);
    expect(find.text('立即重试'), findsOneWidget);
    expect(find.text('停止自动重试'), findsOneWidget);

    await tester.tap(find.text('停止自动重试'));
    await tester.pump();
    expect(controller.stopAutoRetryCalls, 1);

    await tester.tap(find.text('立即重试'));
    await tester.pump();
    expect(controller.retryNowCalls, 1);
  });

  testWidgets(
    'retry token reads the live retrying progress, not stale failures',
    (tester) async {
      final retryAt = DateTime.now().toUtc().add(const Duration(seconds: 8));
      final snapshot = fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.retryScheduled,
        completedChunks: 0,
        totalChunks: 2,
        activeChunks: 0,
        failureKind: LearningGenerationFailureKind.network,
        // The display-only failed set is empty here; the real retry state lives
        // in progress.retryingChunks.
        failedChunkIndices: const {},
        retryPolicy: const GenerationRetryPolicy(),
        chunkCheckpoints: [
          const GenerationChunkCheckpoint(index: 0),
          GenerationChunkCheckpoint(
            index: 1,
            networkAutoRetriesUsed: 1,
            failure: _networkBeforeSendFailure(),
            nextAutoRetryAt: retryAt,
          ),
        ],
        progress: LearningGenerationTaskProgress(
          completedChunks: 0,
          totalChunks: 2,
          activeChunks: 0,
          stage: LearningGenerationStage.generating,
          currentChunkIndex: 1,
          retryingChunks: const {1},
          nextAutoRetryAt: retryAt,
        ),
      );
      final controller = FakeLearningGenerationTaskController(
        initialSnapshot: snapshot,
      );
      await tester.pumpWidget(_harness(controller));
      await tester.pump();

      expect(find.textContaining('自动重试 1/1'), findsOneWidget);
    },
  );

  testWidgets('retry token reads word-level attempts during word retries', (
    tester,
  ) async {
    final retryAt = DateTime.now().toUtc().add(const Duration(seconds: 8));
    final wordFailure = GenerationFailure(
      kind: LearningGenerationFailureKind.network,
      category: GenerationFailureCategory.networkBeforeSend,
      action: GenerationFailureAction.retryNow,
      stage: LearningGenerationStage.generating,
      chunkIndex: 0,
      requestDefinitelyNotSent: true,
    );
    final snapshot = fakeTaskSnapshot(
      phase: LearningGenerationTaskPhase.retryScheduled,
      completedChunks: 0,
      totalChunks: 1,
      activeChunks: 0,
      failureKind: LearningGenerationFailureKind.network,
      failedChunkIndices: const {0},
      retryPolicy: const GenerationRetryPolicy(),
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          // The two-stage pipeline leaves the chunk counter at zero and owns
          // the retry budget on the failing word instead.
          networkAutoRetriesUsed: 0,
          failure: wordFailure,
          nextAutoRetryAt: retryAt,
          wordStates: [
            const GenerationWordCheckpoint(
              word: ExtractedWord(headword: 'alpha'),
            ),
            GenerationWordCheckpoint(
              word: const ExtractedWord(headword: 'beta'),
              networkAutoRetriesUsed: 1,
              failure: wordFailure,
              nextAutoRetryAt: retryAt,
            ),
          ],
        ),
      ],
      progress: LearningGenerationTaskProgress(
        completedChunks: 0,
        totalChunks: 1,
        activeChunks: 0,
        stage: LearningGenerationStage.generating,
        currentChunkIndex: 0,
        retryingChunks: const {0},
        nextAutoRetryAt: retryAt,
      ),
    );
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: snapshot,
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.textContaining('自动重试 1/1'), findsOneWidget);
  });

  testWidgets('retry token reads the component retry budget', (tester) async {
    final retryAt = DateTime.now().toUtc().add(const Duration(seconds: 8));
    final componentFailure = GenerationFailure(
      kind: LearningGenerationFailureKind.network,
      category: GenerationFailureCategory.networkBeforeSend,
      action: GenerationFailureAction.retryNow,
      stage: LearningGenerationStage.generating,
      chunkIndex: 0,
      requestDefinitelyNotSent: true,
      callCategory: GenerationCallCategory.wordCoreRepair,
    );
    final snapshot = fakeTaskSnapshot(
      phase: LearningGenerationTaskPhase.retryScheduled,
      completedChunks: 0,
      totalChunks: 1,
      activeChunks: 0,
      failureKind: LearningGenerationFailureKind.network,
      failedChunkIndices: const {0},
      retryPolicy: const GenerationRetryPolicy(),
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          failure: componentFailure,
          nextAutoRetryAt: retryAt,
          wordStates: [
            GenerationWordCheckpoint(
              word: const ExtractedWord(headword: 'alpha'),
              networkAutoRetriesUsed: 0,
              componentNetworkAutoRetriesUsed: const {
                WordGenerationComponent.core: 1,
              },
              failure: componentFailure,
              nextAutoRetryAt: retryAt,
            ),
          ],
        ),
      ],
      progress: LearningGenerationTaskProgress(
        completedChunks: 0,
        totalChunks: 1,
        activeChunks: 0,
        stage: LearningGenerationStage.generating,
        currentChunkIndex: 0,
        retryingChunks: const {0},
        nextAutoRetryAt: retryAt,
      ),
    );

    await tester.pumpWidget(
      _harness(FakeLearningGenerationTaskController(initialSnapshot: snapshot)),
    );
    await tester.pump();

    expect(find.textContaining('自动重试 1/1'), findsOneWidget);
  });

  testWidgets(
    'retry token reads the extraction budget during extraction retries',
    (tester) async {
      final retryAt = DateTime.now().toUtc().add(const Duration(seconds: 8));
      final snapshot = fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.retryScheduled,
        completedChunks: 0,
        totalChunks: 1,
        activeChunks: 0,
        failureKind: LearningGenerationFailureKind.network,
        failedChunkIndices: const {0},
        retryPolicy: const GenerationRetryPolicy(),
        chunkCheckpoints: [
          GenerationChunkCheckpoint(
            index: 0,
            // The extraction stage owns the segment-level budget; the word and
            // chunk counters stay at zero.
            networkAutoRetriesUsed: 0,
            extractNetworkAutoRetriesUsed: 1,
            failure: GenerationFailure(
              kind: LearningGenerationFailureKind.network,
              category: GenerationFailureCategory.networkBeforeSend,
              action: GenerationFailureAction.retryNow,
              stage: LearningGenerationStage.extracting,
              chunkIndex: 0,
              requestDefinitelyNotSent: true,
            ),
            nextAutoRetryAt: retryAt,
          ),
        ],
        progress: LearningGenerationTaskProgress(
          completedChunks: 0,
          totalChunks: 1,
          activeChunks: 0,
          stage: LearningGenerationStage.extracting,
          currentChunkIndex: 0,
          retryingChunks: const {0},
          nextAutoRetryAt: retryAt,
        ),
      );
      final controller = FakeLearningGenerationTaskController(
        initialSnapshot: snapshot,
      );
      await tester.pumpWidget(_harness(controller));
      await tester.pump();

      // The paused stage line renders the extracting copy from Task 5.
      expect(find.textContaining('提取单词'), findsOneWidget);
      expect(find.textContaining('自动重试 1/1'), findsOneWidget);
    },
  );

  testWidgets('running task shows extraction stage and word progress', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        completedChunks: 0,
        totalChunks: 2,
        activeChunks: 1,
        progress: const LearningGenerationTaskProgress(
          completedChunks: 0,
          totalChunks: 2,
          activeChunks: 1,
          stage: LearningGenerationStage.extracting,
          completedWords: 5,
          totalWords: 20,
        ),
      ),
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.text('已完成 5 词 · 跳过 0 词'), findsOneWidget);
  });

  testWidgets('below-gate pause separates completed and skipped words', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: _belowGateSnapshot(),
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.text('已完成 7 词 · 跳过 2 词'), findsOneWidget);
    expect(find.textContaining('生成词数不足一半，任务已暂停'), findsOneWidget);
    expect(find.byKey(const Key('retry-skipped-words')), findsOneWidget);

    await tester.tap(find.byKey(const Key('retry-skipped-words')));
    await tester.pumpAndSettle();

    expect(controller.background.startedTaskIds, ['learning.test']);
    expect(
      controller.state.snapshot?.phase,
      LearningGenerationTaskPhase.running,
    );
    expect(controller.retryNowCalls, 0);
  });

  testWidgets('below-gate backfill is disabled while the task is busy', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: _belowGateSnapshot(),
    );
    controller.state = controller.state.copyWith(busy: true);
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    final button = tester.widget<FilledButton>(
      find.byKey(const Key('retry-skipped-words')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('schema failures render a distinct viewIssues action', (
    tester,
  ) async {
    final snapshot = fakeTaskSnapshot(
      phase: LearningGenerationTaskPhase.paused,
      completedChunks: 2,
      totalChunks: 2,
      activeChunks: 0,
      failureKind: LearningGenerationFailureKind.schemaInvalid,
      chunkCheckpoints: const [
        GenerationChunkCheckpoint(index: 0),
        GenerationChunkCheckpoint(index: 1),
      ],
    );
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: snapshot,
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.text('查看问题'), findsOneWidget);

    await tester.tap(find.text('查看问题'));
    await tester.pumpAndSettle();
    expect(find.text('本地校验发现问题'), findsOneWidget);
    // The safe message appears both in the paused body and the issue sheet.
    expect(
      find.textContaining(
        learningGenerationSafeMessage(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      ),
      findsWidgets,
    );
  });

  testWidgets('issue sheet shows readable details and copies them', (
    tester,
  ) async {
    final clipboardWrites = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        final arguments = call.arguments as Map<Object?, Object?>;
        clipboardWrites.add(arguments['text']! as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final snapshot = fakeTaskSnapshot(
      phase: LearningGenerationTaskPhase.paused,
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      failureKind: LearningGenerationFailureKind.schemaInvalid,
      failedChunkIndices: const {0, 1},
      chunkCheckpoints: [
        const GenerationChunkCheckpoint(index: 0),
        GenerationChunkCheckpoint(
          index: 1,
          generationAttempts: 1,
          reviewAttempts: 2,
          repairAttempts: 3,
          failure: GenerationFailure(
            kind: LearningGenerationFailureKind.schemaInvalid,
            category: GenerationFailureCategory.output,
            action: GenerationFailureAction.viewIssues,
            stage: LearningGenerationStage.repairing,
            chunkIndex: 1,
            issues: const [
              LearningValidationError(
                path: 'packs[0].words[0].questions[0].answers',
                message: '选择题必须恰好一个答案',
              ),
              LearningValidationError(
                path: 'packs[0].words[1].forms',
                message: '必须包含原形',
              ),
            ],
          ),
        ),
      ],
      progress: const LearningGenerationTaskProgress(
        completedChunks: 1,
        totalChunks: 2,
        activeChunks: 0,
        stage: LearningGenerationStage.repairing,
        currentChunkIndex: 0,
      ),
    );
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: snapshot,
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    await tester.tap(find.text('查看问题'));
    await tester.pumpAndSettle();

    expect(find.text('本地校验发现问题'), findsOneWidget);
    expect(find.textContaining('第 1 个单词 · 第 1 道题 · 答案'), findsOneWidget);
    expect(find.text('选择题必须恰好一个答案'), findsOneWidget);
    expect(find.text('packs[0].words[0].questions[0].answers'), findsOneWidget);
    expect(find.text('已尝试：生成 1 次 · 审校 2 次 · 修复 3 次'), findsOneWidget);
    expect(find.textContaining('本段 1/2'), findsWidgets);

    await tester.tap(find.text('复制详情'));
    await tester.pumpAndSettle();

    expect(clipboardWrites, hasLength(1));
    expect(
      clipboardWrites.single,
      contains('packs[0].words[0].questions[0].answers'),
    );
    expect(clipboardWrites.single, contains('packs[0].words[1].forms'));
  });

  testWidgets('legacy issue sheet keeps the safe message', (tester) async {
    final snapshot = fakeTaskSnapshot(
      phase: LearningGenerationTaskPhase.paused,
      completedChunks: 2,
      totalChunks: 2,
      activeChunks: 0,
      failureKind: LearningGenerationFailureKind.schemaInvalid,
      chunkCheckpoints: const [
        GenerationChunkCheckpoint(index: 0),
        GenerationChunkCheckpoint(index: 1),
      ],
    );
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: snapshot,
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    await tester.tap(find.text('查看问题'));
    await tester.pumpAndSettle();

    expect(
      find.textContaining(
        learningGenerationSafeMessage(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      ),
      findsWidgets,
    );
    expect(find.text('这条旧任务没有保存逐项校验详情。'), findsOneWidget);
    expect(find.text('复制详情'), findsNothing);
  });

  testWidgets('malformed output pause keeps manual retry reachable', (
    tester,
  ) async {
    final snapshot = fakeTaskSnapshot(
      phase: LearningGenerationTaskPhase.paused,
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      failureKind: LearningGenerationFailureKind.invalidJson,
      chunkCheckpoints: const [
        GenerationChunkCheckpoint(index: 0),
        GenerationChunkCheckpoint(index: 1),
      ],
    );
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: snapshot,
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    // The failure's recommended action stays primary, but the paid manual
    // retry must never become unreachable from a paused task.
    expect(find.text('查看问题'), findsOneWidget);
    expect(find.text('立即重试'), findsOneWidget);

    await tester.tap(find.text('立即重试'));
    await tester.pumpAndSettle();
    expect(controller.retryNowCalls, 1);
  });
  testWidgets('uncertain network failure has no auto-retry countdown', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: _uncertainNetworkPausedSnapshot(),
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.textContaining('结果不确定'), findsOneWidget);
    expect(find.text('停止自动重试'), findsNothing);
    expect(find.textContaining('秒后自动重试'), findsNothing);
    expect(find.text('立即重试'), findsOneWidget);
  });

  testWidgets('paused task offers model replacement', (tester) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.paused,
        completedChunks: 2,
        totalChunks: 8,
        activeChunks: 0,
        failureKind: LearningGenerationFailureKind.unauthorized,
      ),
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.text('生成已暂停'), findsOneWidget);
    expect(find.text('认证失败，请检查 API Key 是否有效'), findsOneWidget);
    expect(find.text('更换模型'), findsOneWidget);
  });

  testWidgets('ready task opens the confirmation page', (tester) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.ready,
        completedChunks: 8,
        totalChunks: 8,
        activeChunks: 0,
      ),
    );

    await tester.pumpWidget(_harness(controller));
    await tester.pumpAndSettle();

    expect(find.text('确认页'), findsOneWidget);
  });

  testWidgets('failed task clear action cancels and deletes the task', (
    tester,
  ) async {
    final controller = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.failed,
        failureKind: LearningGenerationFailureKind.unknown,
      ),
    );
    await tester.pumpWidget(_harness(controller));
    await tester.pump();

    expect(find.text('学习资料生成失败'), findsOneWidget);

    await tester.tap(find.text('清除任务'));
    await tester.pumpAndSettle();

    expect(controller.cancelCalls, 1);
    expect(find.text('数据管理页'), findsOneWidget);
  });
}
