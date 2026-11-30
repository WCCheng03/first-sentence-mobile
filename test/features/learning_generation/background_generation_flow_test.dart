import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/app.dart';
import 'package:first_sentence_mobile/app_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide LlmProfile;
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/generated_draft_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_background_handler.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/in_process_learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_editor.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_prompts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_generation_task_progress_screen.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../support/learning_generation_background_fakes.dart';
import '../../support/learning_generation_fakes.dart';

void main() {
  late AppDatabase db;
  late _FlowGenerationController generation;
  late _CorruptibleTaskStore store;
  late _FlowBackgroundService background;
  late _MemoryGeneratedDraftStore draftStore;
  late ProviderContainer container;
  final clock = FixedLearningClock(DateTime.utc(2026, 10, 28, 12));

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    ProviderContainer? containerRef;
    generation = _FlowGenerationController(
      db,
      cleanupImportedTask: () async {
        await containerRef!
            .read(learningGenerationTaskControllerProvider.notifier)
            .completeImportedTask();
      },
    );
    store = _CorruptibleTaskStore();
    background = _FlowBackgroundService();
    draftStore = _MemoryGeneratedDraftStore();
    container = ProviderContainer(
      overrides: [
        learningGenerationTaskStoreProvider.overrideWithValue(store),
        learningGenerationDraftStoreProvider.overrideWithValue(draftStore),
        learningGenerationBackgroundServiceProvider.overrideWithValue(
          background,
        ),
        learningGenerationBackgroundEnabledProvider.overrideWithValue(true),
        libraryRepositoryProvider.overrideWithValue(generation.fakeLibrary),
        learningGenerationControllerProvider.overrideWith((ref) => generation),
        learningClockProvider.overrideWithValue(clock),
      ],
    );
    containerRef = container;
  });

  tearDown(() async {
    container.dispose();
    await background.dispose();
    await db.close();
  });

  test('flow merge fixture is valid', () async {
    try {
      final result = await GeneratedPackMerger(library: generation.fakeLibrary)
          .merge(
            source: _source(),
            chunks: [_completed(1).draft, _completed(0).draft],
            packId: 'generated.debug',
            exportedAt: DateTime.utc(2026, 10, 28, 12),
          );
      expect(result.file.packs.single.words, hasLength(2));
    } on LearningGenerationException catch (error) {
      fail('paths=${error.paths}');
    }
  });

  test('background flow can complete while the progress page is not mounted', () async {
    final controller = container.read(
      learningGenerationTaskControllerProvider.notifier,
    );
    await controller.start(file: _file('source text'), profile: _profile());
    final started = store.snapshot!;
    store.snapshot = _awaitingMergeSnapshot(
      taskId: started.taskId,
      packId: started.packId,
    );

    background.emitPhase(LearningGenerationTaskPhase.awaitingMerge);
    await _waitUntil(
      () =>
          controller.state.snapshot?.phase ==
              LearningGenerationTaskPhase.ready ||
          controller.state.snapshot?.phase ==
              LearningGenerationTaskPhase.failed,
    );

    expect(
      controller.state.snapshot?.phase,
      LearningGenerationTaskPhase.ready,
      reason:
          'task=${controller.state.snapshot?.phase} failure=${controller.state.snapshot?.failureKind} generation=${generation.state.phase}',
    );
    expect(store.snapshot!.phase, LearningGenerationTaskPhase.ready);
    expect(generation.state.draft, isNotNull);
    expect(generation.state.draft!.file.packs, isNotEmpty);

    generation.markImportSuccess();
    // The success screen owns cleanup: the run is only marked imported here.
    await _waitUntil(
      () => store.snapshot?.phase == LearningGenerationTaskPhase.imported,
    );
    expect(store.snapshot, isNotNull);
    expect(generation.state.draft, isNotNull);

    await generation.leaveSuccess();
    await _waitUntil(() => store.snapshot == null);
    expect(controller.state.snapshot, isNull);

    expect(background.stopCalls, greaterThanOrEqualTo(1));
  });

  test('retrySkippedWords keeps the ready draft until a new ready snapshot arrives', () async {
    final controller = container.read(
      learningGenerationTaskControllerProvider.notifier,
    );
    const taskId = 'learning.retrygaps';
    final merged = await GeneratedPackMerger(library: generation.fakeLibrary)
        .merge(
          source: _source(),
          chunks: [_completed(0).draft],
          packId: 'generated.retrygaps',
          exportedAt: DateTime.utc(2026, 10, 28, 12),
        );
    final oldReady = encodeLearningContent(merged.file);
    store.snapshot = _gapReadySnapshot(
      taskId: taskId,
      packId: 'generated.retrygaps',
      readyFileJson: oldReady,
    );

    await controller.bootstrap();

    final restoredDraft = generation.state.draft;
    expect(restoredDraft, isNotNull);
    expect(restoredDraft!.skippedWords, hasLength(1));

    expect(await controller.retrySkippedWords(), isTrue);

    expect(
      controller.state.snapshot!.phase,
      LearningGenerationTaskPhase.running,
    );
    expect(controller.state.snapshot!.readyFileJson, oldReady);
    expect(generation.state.draft, same(restoredDraft));
    expect(background.startedTaskIds, [taskId]);

    final edited = const GeneratedPackEditor().updatePack(
      merged.file,
      title: '补生成完成',
    );
    // Mirror the background run: a new ready snapshot arrives together
    // with its refreshed encrypted work draft.
    draftStore.draft = draftStore.draft!.copyWith(
      latestFile: edited,
      lastValidFile: edited,
      updatedAt: clock.nowUtc(),
    );
    store.snapshot = store.snapshot!.copyWith(
      phase: LearningGenerationTaskPhase.ready,
      readyFileJson: encodeLearningContent(edited),
      skippedWords: const [],
      skippedChunks: const [],
    );
    background.emitPhase(LearningGenerationTaskPhase.ready);

    await _waitUntil(
      () =>
          controller.state.snapshot?.phase == LearningGenerationTaskPhase.ready,
    );
    expect(generation.state.draft?.file.packs.single.title, '补生成完成');
    expect(
      controller.state.snapshot!.readyFileJson,
      encodeLearningContent(edited),
    );
    await controller.flushDraft();
    await controller.closeDraftAutosave();
  });

  test(
    'retrySkippedWords stops the service and preserves gaps when start fails',
    () async {
      final controller = container.read(
        learningGenerationTaskControllerProvider.notifier,
      );
      const taskId = 'learning.retryfail';
      final merged = await GeneratedPackMerger(library: generation.fakeLibrary)
          .merge(
            source: _source(),
            chunks: [_completed(0).draft],
            packId: 'generated.retryfail',
            exportedAt: DateTime.utc(2026, 10, 28, 12),
          );
      store.snapshot = _gapReadySnapshot(
        taskId: taskId,
        packId: 'generated.retryfail',
        readyFileJson: encodeLearningContent(merged.file),
      );
      await controller.bootstrap();

      final original = store.snapshot!;
      final originalDraft = generation.state.draft;
      final stopsBeforeRetry = background.stopCalls;
      background.failStarts = true;

      expect(await controller.retrySkippedWords(), isFalse);

      expect(background.startedTaskIds, [taskId]);
      expect(background.stopCalls, stopsBeforeRetry + 1);
      expect(store.snapshot!.phase, LearningGenerationTaskPhase.ready);
      expect(store.snapshot!.skippedWords, original.skippedWords);
      expect(
        store.snapshot!.chunkCheckpoints.first.wordStates.last.status,
        GenerationWordStatus.skipped,
      );
      expect(generation.state.draft, same(originalDraft));
      expect(
        controller.state.failureKind,
        LearningGenerationFailureKind.taskStartFailed,
      );
      await controller.flushDraft();
      await controller.closeDraftAutosave();
    },
  );

  testWidgets('app lifecycle flush persists a pending edit', (tester) async {
    final controller = container.read(
      learningGenerationTaskControllerProvider.notifier,
    );
    final merged = await GeneratedPackMerger(library: generation.fakeLibrary)
        .merge(
          source: _source(),
          chunks: [_completed(1).draft, _completed(0).draft],
          packId: 'generated.lifecycle',
          exportedAt: DateTime.utc(2026, 10, 28, 12),
        );
    store.snapshot =
        _awaitingMergeSnapshot(
          taskId: 'learning.lifecycle',
          packId: 'generated.lifecycle',
        ).copyWith(
          phase: LearningGenerationTaskPhase.ready,
          readyFileJson: encodeLearningContent(merged.file),
          draftFileId: activeGeneratedDraftFileId,
        );
    await controller.bootstrap();

    final restored = generation.state.draft!;
    final editedFile = const GeneratedPackEditor().updatePack(
      restored.file,
      title: '生命周期编辑',
    );
    final editedDraft = restored.copyWith(file: editedFile);
    final draftWritesBeforeEdit = draftStore.writeCount;

    await controller.persistEditedState(
      LearningGenerationState(
        phase: LearningGenerationPhase.ready,
        draft: editedDraft,
        source: editedDraft.source,
      ),
    );
    expect(draftStore.writeCount, draftWritesBeforeEdit);

    final lifecycleFlusher = container.read(
      learningGenerationAppLifecycleDraftFlusherProvider,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.runAsync(() => lifecycleFlusher.lastFlush);

    expect(draftStore.writeCount, draftWritesBeforeEdit + 1);
    expect(draftStore.draft!.latestFile.packs.single.title, '生命周期编辑');
  });

  testWidgets('notification route opens task progress', (tester) async {
    final background = FakeLearningGenerationBackgroundService();
    addTearDown(background.dispose);
    final router = _flowRouter(
      progressBuilder: (_, __) => const Scaffold(body: Text('任务进度页')),
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningGenerationBackgroundEnabledProvider.overrideWithValue(true),
          learningGenerationBackgroundServiceProvider.overrideWithValue(
            background,
          ),
        ],
        child: LearningGenerationNotificationRouteListener(
          router: router,
          child: MaterialApp.router(
            theme: buildAppTheme(),
            routerConfig: router,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    background.emitNotificationRoute(
      LearningGenerationBackgroundRoutes.progress,
    );
    await tester.pumpAndSettle();

    expect(find.text('任务进度页'), findsOneWidget);

    router.go('/home');
    await tester.pumpAndSettle();
    background.emitNotificationRoute(
      LearningGenerationBackgroundRoutes.progress,
    );
    await tester.pumpAndSettle();

    expect(find.text('任务进度页'), findsOneWidget);
  });

  testWidgets('notification route opens confirmation when ready', (
    tester,
  ) async {
    final background = FakeLearningGenerationBackgroundService();
    addTearDown(background.dispose);
    final taskController = FakeLearningGenerationTaskController(
      initialSnapshot: fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.ready,
        completedChunks: 8,
        totalChunks: 8,
        activeChunks: 0,
      ),
    );
    addTearDown(taskController.background.dispose);
    final router = _flowRouter(
      progressBuilder: (_, __) => const LearningGenerationTaskProgressScreen(),
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          learningGenerationBackgroundEnabledProvider.overrideWithValue(true),
          learningGenerationBackgroundServiceProvider.overrideWithValue(
            background,
          ),
          learningGenerationTaskControllerProvider.overrideWith(
            (ref) => taskController,
          ),
        ],
        child: LearningGenerationNotificationRouteListener(
          router: router,
          child: MaterialApp.router(
            theme: buildAppTheme(),
            routerConfig: router,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    background.emitNotificationRoute(
      LearningGenerationBackgroundRoutes.progress,
    );
    await tester.pumpAndSettle();

    expect(find.text('确认页'), findsOneWidget);
  });

  test(
    'resume after kill keeps completed chunk and retries running chunk',
    () async {
      store.snapshot = _runningSnapshot();
      final controller = container.read(
        learningGenerationTaskControllerProvider.notifier,
      );

      await controller.bootstrap();

      expect(controller.state.snapshot!.completedChunks, hasLength(1));
      expect(controller.state.snapshot!.completedChunks.single.index, 0);
      expect(controller.state.snapshot!.runningChunkIndices, isEmpty);
      expect(
        controller.state.snapshot!.phase,
        LearningGenerationTaskPhase.running,
      );
      expect(background.startedTaskIds, [store.snapshot!.taskId]);
      expect(store.snapshot!.runningChunkIndices, isEmpty);
    },
  );

  test('expired task is deleted and a new task can start', () async {
    store.snapshot = _expiredSnapshot();
    final controller = container.read(
      learningGenerationTaskControllerProvider.notifier,
    );

    await controller.bootstrap();
    expect(store.snapshot, isNull);

    await controller.start(file: _file('new source'), profile: _profile());

    expect(store.snapshot, isNotNull);
    expect(store.snapshot!.phase, LearningGenerationTaskPhase.preparing);
    expect(store.snapshot!.taskId, isNot('learning.expired'));
  });

  test('cancel stops the service and deletes all task files', () async {
    final controller = container.read(
      learningGenerationTaskControllerProvider.notifier,
    );
    await controller.start(file: _file('cancel source'), profile: _profile());

    await controller.cancel();

    expect(store.snapshot, isNull);
    expect(store.sourceBytes, isEmpty);
    expect(background.stopCalls, greaterThanOrEqualTo(1));
  });

  test(
    'corrupt task surfaces a safe error and is not silently deleted',
    () async {
      store.snapshot = fakeTaskSnapshot(
        phase: LearningGenerationTaskPhase.paused,
      );
      final original = store.snapshot;
      store.corrupt = true;
      final controller = container.read(
        learningGenerationTaskControllerProvider.notifier,
      );

      await controller.bootstrap();

      // The original task bytes are preserved and the failure is surfaced.
      expect(store.snapshot, same(original));
      expect(controller.state.snapshot, isNull);
      expect(controller.state.failure, isNotNull);

      // An explicit new start remains possible for the user.
      await controller.start(file: _file('after corrupt'), profile: _profile());
      expect(store.snapshot, isNotNull);
      expect(store.snapshot!.sourceFileName, 'notes.txt');
    },
  );

  test('cold-start notification route is accepted only on Android', () {
    expect(
      learningGenerationInitialLocation(
        defaultRouteName: LearningGenerationBackgroundRoutes.progress,
        backgroundEnabled: true,
      ),
      LearningGenerationBackgroundRoutes.progress,
    );
    expect(
      learningGenerationInitialLocation(
        defaultRouteName: LearningGenerationBackgroundRoutes.progress,
        backgroundEnabled: false,
      ),
      '/home',
    );
    expect(
      learningGenerationInitialLocation(
        defaultRouteName: '/',
        backgroundEnabled: true,
      ),
      '/home',
    );
  });

  test('v2 completed work resumes through the real scheduler', () async {
    final resumeStore = _V2JsonTaskStore();
    final llm = ResilientScriptedLlmClient(
      resilientComponentResults(words: const [ResilientWordScript('second')]),
    );
    final executor = ScriptedTaskRunnerExecutor(
      store: resumeStore,
      reader: FakeLearningMaterialReader(
        extracted: fakeExtractedMaterial(_source().text),
      ),
      generatorFactory: (model, apiKey, outputModes) =>
          LearningMaterialGenerator(
            llm: llm,
            space: SpaceId.guest(),
            prompts: const LearningMaterialPrompts(),
            decoder: const ChunkDraftDecoder(),
            outputModes: outputModes,
          ),
    );
    final resumeBackground = InProcessLearningGenerationBackgroundService(
      executor: executor,
      taskStore: resumeStore,
    );
    addTearDown(resumeBackground.dispose);
    final resumeGeneration = _FlowGenerationController(db);
    final resumeContainer = ProviderContainer(
      overrides: [
        learningGenerationTaskStoreProvider.overrideWithValue(resumeStore),
        learningGenerationDraftStoreProvider.overrideWithValue(
          _MemoryGeneratedDraftStore(),
        ),
        learningGenerationBackgroundServiceProvider.overrideWithValue(
          resumeBackground,
        ),
        learningGenerationBackgroundEnabledProvider.overrideWithValue(true),
        libraryRepositoryProvider.overrideWithValue(
          resumeGeneration.fakeLibrary,
        ),
        learningGenerationControllerProvider.overrideWith(
          (ref) => resumeGeneration,
        ),
        learningClockProvider.overrideWithValue(clock),
      ],
    );
    addTearDown(resumeContainer.dispose);

    final running = _runningSnapshot();
    final v2Json = running.toJson()..['schemaVersion'] = 2;
    for (final key in const [
      'structuredOutputModes',
      'skippedWords',
      'skippedChunks',
    ]) {
      v2Json.remove(key);
    }
    v2Json['progress'] = <String, Object?>{
      ...running.progress.toJson(),
      'completedWords': 1,
      'totalWords': 1,
    };
    final decodedV2 = LearningGenerationTaskSnapshot.fromJson(v2Json);
    expect(v2Json['schemaVersion'], 2);
    expect(decodedV2.progress.completedWords, 1);
    expect(decodedV2.progress.totalWords, 1);
    expect(
      decodedV2.chunkCheckpoints.any(
        (checkpoint) => checkpoint.wordStates.any(
          (state) => state.status == GenerationWordStatus.completed,
        ),
      ),
      isTrue,
    );
    resumeStore.rawSnapshot = v2Json;

    final resumeController = resumeContainer.read(
      learningGenerationTaskControllerProvider.notifier,
    );
    await resumeController.bootstrap();

    expect(resumeController.state.snapshot!.schemaVersion, 3);
    expect(resumeController.state.snapshot!.completedChunks.single.index, 0);
    expect(
      resumeController.state.snapshot!.chunkCheckpoints.any(
        (checkpoint) => checkpoint.wordStates.any(
          (state) => state.status == GenerationWordStatus.completed,
        ),
      ),
      isTrue,
    );

    await _waitUntil(
      () =>
          resumeController.state.snapshot?.phase ==
              LearningGenerationTaskPhase.ready ||
          resumeController.state.snapshot?.phase ==
              LearningGenerationTaskPhase.failed,
    );

    expect(
      resumeController.state.snapshot?.phase,
      LearningGenerationTaskPhase.ready,
      reason:
          'task=${resumeController.state.snapshot?.phase} '
          'failure=${resumeController.state.snapshot?.failureKind}',
    );
    final words = resumeGeneration.state.draft!.file.packs.single.words
        .map((word) => word.headword)
        .toList();
    expect(words, containsAll(['word0', 'second']));
    expect(
      llm.schemas.map((schema) => schema.name).toSet(),
      containsAll(<String>[
        'learning_word_extraction',
        'learning_word_core',
        'learning_word_questions',
        'learning_word_review',
      ]),
    );
    await resumeController.flushDraft();
    await resumeController.closeDraftAutosave();
  });

  test('chunk-only backfill reruns extraction and generates a word', () async {
    final backfillStore = _V2JsonTaskStore();
    final llm = ResilientScriptedLlmClient(
      resilientComponentResults(words: const [ResilientWordScript('word1')]),
    );
    final executor = ScriptedTaskRunnerExecutor(
      store: backfillStore,
      reader: FakeLearningMaterialReader(
        extracted: fakeExtractedMaterial(_source().text),
      ),
      generatorFactory: (model, apiKey, outputModes) =>
          LearningMaterialGenerator(
            llm: llm,
            space: SpaceId.guest(),
            prompts: const LearningMaterialPrompts(),
            decoder: const ChunkDraftDecoder(),
            outputModes: outputModes,
          ),
    );
    final backfillBackground = InProcessLearningGenerationBackgroundService(
      executor: executor,
      taskStore: backfillStore,
    );
    addTearDown(backfillBackground.dispose);
    final backfillGeneration = _FlowGenerationController(db);
    final backfillDraftStore = _MemoryGeneratedDraftStore();
    final backfillContainer = ProviderContainer(
      overrides: [
        learningGenerationTaskStoreProvider.overrideWithValue(backfillStore),
        learningGenerationDraftStoreProvider.overrideWithValue(
          backfillDraftStore,
        ),
        learningGenerationBackgroundServiceProvider.overrideWithValue(
          backfillBackground,
        ),
        learningGenerationBackgroundEnabledProvider.overrideWithValue(true),
        libraryRepositoryProvider.overrideWithValue(
          backfillGeneration.fakeLibrary,
        ),
        learningGenerationControllerProvider.overrideWith(
          (ref) => backfillGeneration,
        ),
        learningClockProvider.overrideWithValue(clock),
      ],
    );
    addTearDown(backfillContainer.dispose);

    final merged =
        await GeneratedPackMerger(library: backfillGeneration.fakeLibrary)
            .merge(
              source: _source(),
              chunks: [_completed(0).draft],
              packId: 'generated.chunkbackfill',
              exportedAt: DateTime.utc(2026, 10, 28, 12),
            );
    backfillStore.snapshot = _chunkOnlyReadySnapshot(
      taskId: 'learning.chunkbackfill',
      packId: 'generated.chunkbackfill',
      readyFileJson: encodeLearningContent(merged.file),
    );
    final backfillController = backfillContainer.read(
      learningGenerationTaskControllerProvider.notifier,
    );
    await backfillController.bootstrap();

    expect(await backfillController.retrySkippedWords(), isTrue);
    await _waitUntil(
      () =>
          backfillController.state.snapshot?.phase ==
              LearningGenerationTaskPhase.ready ||
          backfillController.state.snapshot?.phase ==
              LearningGenerationTaskPhase.failed ||
          backfillController.state.snapshot?.phase ==
              LearningGenerationTaskPhase.paused,
    );

    expect(
      backfillController.state.snapshot?.phase,
      LearningGenerationTaskPhase.ready,
      reason:
          'task=${backfillController.state.snapshot?.phase} '
          'failure=${backfillController.state.snapshot?.failureKind}',
    );
    expect(
      llm.schemas
          .where((schema) => schema.name == 'learning_word_extraction')
          .length,
      1,
      reason: 'The synthetic empty extraction must not satisfy the retry.',
    );
    final retriedExtraction =
        backfillController.state.snapshot!.chunkCheckpoints[1].extraction;
    expect(retriedExtraction?.words.single.headword, 'word1');
    expect(
      backfillGeneration.state.draft!.file.packs.single.words
          .map((word) => word.headword)
          .toList(),
      containsAll(['word0', 'word1']),
    );
    await backfillController.flushDraft();
    await backfillController.closeDraftAutosave();
  });
}

GoRouter _flowRouter({
  required Widget Function(BuildContext context, GoRouterState state)
  progressBuilder,
}) {
  return GoRouter(
    initialLocation: '/home',
    routes: [
      GoRoute(
        path: '/home',
        builder: (_, __) => const Scaffold(body: Text('首页')),
      ),
      GoRoute(
        path: LearningGenerationBackgroundRoutes.progress,
        builder: progressBuilder,
      ),
      GoRoute(
        path: '/learning/generate/confirm',
        builder: (_, __) => const Scaffold(body: Text('确认页')),
      ),
    ],
  );
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition was not met before timeout.');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

PickedDeviceFile _file(String text) {
  return PickedDeviceFile(
    fileName: 'notes.txt',
    bytes: Uint8List.fromList(utf8.encode(text)),
  );
}

LlmProfile _profile() {
  return fakeTaskProfile();
}

ExtractedLearningMaterial _source() {
  return const ExtractedLearningMaterial(
    kind: LearningMaterialKind.txt,
    fileName: 'notes.txt',
    text: 'first source second source',
    sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
    pageCount: 0,
    textBearingPageCount: 0,
  );
}

List<LearningMaterialChunk> _chunks() => const [
  LearningMaterialChunk(index: 0, text: 'first source'),
  LearningMaterialChunk(index: 1, text: 'second source'),
];

LearningGenerationTaskSnapshot _awaitingMergeSnapshot({
  required String taskId,
  required String packId,
}) {
  final now = DateTime.utc(2026, 10, 28, 12);
  final completed = [_completed(1), _completed(0)];
  return LearningGenerationTaskSnapshot(
    taskId: taskId,
    packId: packId,
    phase: LearningGenerationTaskPhase.awaitingMerge,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    source: _source(),
    sourceFileName: 'notes.txt',
    chunks: _chunks(),
    completedChunks: completed,
    progress: const LearningGenerationTaskProgress(
      completedChunks: 2,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
  );
}

LearningGenerationTaskSnapshot _gapReadySnapshot({
  required String taskId,
  required String packId,
  required String readyFileJson,
}) {
  final now = DateTime.utc(2026, 10, 28, 12);
  final completed = _completed(0).draft;
  return LearningGenerationTaskSnapshot(
    taskId: taskId,
    packId: packId,
    phase: LearningGenerationTaskPhase.ready,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    source: _source(),
    sourceFileName: 'notes.txt',
    chunks: _chunks(),
    readyFileJson: readyFileJson,
    chunkCheckpoints: [
      GenerationChunkCheckpoint(
        index: 0,
        reviewedDraft: completed,
        wordStates: [
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'word0'),
            reviewed: completed.reviewed.words.single,
            status: GenerationWordStatus.completed,
          ),
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'gap'),
            status: GenerationWordStatus.skipped,
            skipReason: WordSkipReason.coreInvalid,
          ),
        ],
      ),
    ],
    skippedWords: const [
      SkippedGeneratedWord(
        headword: 'gap',
        chunkIndex: 0,
        stage: LearningGenerationStage.generating,
        reason: WordSkipReason.coreInvalid,
      ),
    ],
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
  );
}

LearningGenerationTaskSnapshot _runningSnapshot() {
  final now = DateTime.utc(2026, 10, 28, 12);
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.resume',
    packId: 'generated.resume',
    phase: LearningGenerationTaskPhase.running,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    source: _source(),
    sourceFileName: 'notes.txt',
    chunks: _chunks(),
    completedChunks: [_completed(0)],
    runningChunkIndices: const {1},
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 1,
      stage: LearningGenerationStage.generating,
    ),
  );
}

LearningGenerationTaskSnapshot _chunkOnlyReadySnapshot({
  required String taskId,
  required String packId,
  required String readyFileJson,
}) {
  final now = DateTime.utc(2026, 10, 28, 12);
  final completed = _completed(0).draft;
  final emptyDraft = ChunkDraft(
    title: '',
    description: '',
    language: const LearningLanguage(code: '', name: ''),
    words: const [],
  );
  final emptyExtraction = WordExtraction(
    title: '',
    description: '',
    language: const LearningLanguage(code: '', name: ''),
    words: const [],
  );
  return LearningGenerationTaskSnapshot(
    taskId: taskId,
    packId: packId,
    phase: LearningGenerationTaskPhase.ready,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    source: _source(),
    sourceFileName: 'notes.txt',
    chunks: _chunks(),
    readyFileJson: readyFileJson,
    chunkCheckpoints: [
      GenerationChunkCheckpoint(
        index: 0,
        extraction: WordExtraction(
          title: '测试',
          description: '测试描述',
          language: const LearningLanguage(code: 'en', name: '英语'),
          words: const [ExtractedWord(headword: 'word0')],
        ),
        reviewedDraft: completed,
        wordStates: [
          GenerationWordCheckpoint(
            word: const ExtractedWord(headword: 'word0'),
            reviewed: completed.reviewed.words.single,
            status: GenerationWordStatus.completed,
          ),
        ],
      ),
      GenerationChunkCheckpoint(
        index: 1,
        extraction: emptyExtraction,
        reviewedDraft: ReviewedChunkDraft(
          initial: emptyDraft,
          reviewed: emptyDraft,
        ),
        wordStates: const [],
      ),
    ],
    skippedChunks: const [
      SkippedGeneratedChunk(
        chunkIndex: 1,
        stage: LearningGenerationStage.extracting,
        reason: defaultSkippedChunkReason,
      ),
    ],
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
      completedWords: 1,
      totalWords: 1,
    ),
  );
}

LearningGenerationTaskSnapshot _expiredSnapshot() {
  final now = DateTime.utc(2026, 10, 28, 12);
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.expired',
    packId: 'generated.expired',
    phase: LearningGenerationTaskPhase.paused,
    createdAt: now.subtract(const Duration(days: 32)),
    updatedAt: now.subtract(const Duration(days: 31)),
    exportedAt: now.subtract(const Duration(days: 32)),
    model: LearningGenerationTaskModelSnapshot.fromProfile(_profile()),
    sourceFileName: 'notes.txt',
    progress: const LearningGenerationTaskProgress(
      completedChunks: 0,
      totalChunks: 0,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
  );
}

CompletedLearningChunk _completed(int index) {
  final draft = ChunkDraft(
    title: '测试',
    description: '测试描述',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [
      ChunkWordDraft(
        headword: 'word$index',
        definitions: ['释义$index'],
        senseKey: 'word$index',
        forms: [LearningForm(key: 'base', text: 'word$index', label: '原形')],
        questions: [
          ChunkQuestionDraft(
            type: LearningQuestionType.choice,
            stem: 'word$index 的意思？',
            options: ['释义$index', '其他'],
            answers: ['释义$index'],
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.fillBlank,
            stem: 'I ___ $index.',
            answers: ['word$index'],
            formKey: 'base',
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.dictation,
            stem: '听写 $index。',
            answers: ['word$index'],
            formKey: 'base',
          ),
        ],
      ),
    ],
  );
  return CompletedLearningChunk(
    index: index,
    draft: ReviewedChunkDraft(initial: draft, reviewed: draft),
  );
}

class _CorruptibleTaskStore extends FakeLearningGenerationTaskStore {
  bool corrupt = false;

  @override
  Future<LearningGenerationTaskSnapshot?> readSnapshot() async {
    if (!corrupt) {
      return super.readSnapshot();
    }
    // Mirror the real encrypted store: unreadable task data throws a safe
    // corruption error instead of deleting the persisted task.
    corrupt = false;
    throw const LearningGenerationTaskCorruptException();
  }
}

class _FlowBackgroundService extends FakeLearningGenerationBackgroundService {
  bool failStarts = false;

  @override
  Future<void> start(String taskId) async {
    await super.start(taskId);
    if (failStarts) {
      throw StateError('Injected service start failure.');
    }
  }
}

class _V2JsonTaskStore extends FakeLearningGenerationTaskStore {
  Map<String, Object?>? rawSnapshot;

  @override
  Future<LearningGenerationTaskSnapshot?> readSnapshot() async {
    final raw = rawSnapshot;
    if (raw != null) {
      return LearningGenerationTaskSnapshot.fromJson(raw);
    }
    return super.readSnapshot();
  }

  @override
  Future<void> writeSnapshot(LearningGenerationTaskSnapshot snapshot) async {
    rawSnapshot = snapshot.toJson();
    await super.writeSnapshot(snapshot);
  }
}

class _FlowGenerationController extends LearningGenerationController {
  factory _FlowGenerationController(
    AppDatabase database, {
    Future<void> Function()? cleanupImportedTask,
  }) {
    final library = FakeLearningLibraryRepository(database);
    final service = LearningGenerationService(
      reader: FakeLearningMaterialReader(
        extracted: fakeExtractedMaterial('first source second source'),
      ),
      chunker: const LearningMaterialChunker(),
      generator: FakeLearningMaterialGenerator(),
      merger: GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: FixedLearningClock(DateTime.utc(2026, 10, 28, 12)),
    );
    return _FlowGenerationController._(
      library,
      service,
      cleanupImportedTask: cleanupImportedTask,
    );
  }

  _FlowGenerationController._(
    this.fakeLibrary,
    LearningGenerationService service, {
    super.cleanupImportedTask,
  }) : super(service: service, library: fakeLibrary, onLibraryChanged: () {});

  final FakeLearningLibraryRepository fakeLibrary;

  void markImportSuccess() {
    state = state.copyWith(phase: LearningGenerationPhase.success, busy: false);
  }
}

class _MemoryGeneratedDraftStore implements GeneratedDraftStore {
  StoredGeneratedDraft? draft;
  int writeCount = 0;

  @override
  Future<void> delete() async {
    draft = null;
  }

  @override
  Future<GeneratedDraftReadResult> read() async =>
      GeneratedDraftReadResult(draft: draft);

  @override
  Future<void> write(StoredGeneratedDraft draft) async {
    writeCount++;
    this.draft = draft;
  }
}
