import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide VoiceProfile, ConversationRole, LlmProfile;
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/learning_material_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/generated_pack_confirm_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/in_process_learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_generation_task_progress_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_material_source_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/presentation/learning_data_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';

import '../../support/harness.dart';
import '../../support/learning_generation_background_fakes.dart';
import '../../support/learning_generation_fakes.dart';

/// Material text for the generated travel pack; must never reach storage.
const String travelText = 'She commutes to work by train.';
final DateTime flowNow = DateTime.utc(2026, 10, 27, 8);

PickedDeviceFile travelFile() => PickedDeviceFile(
  fileName: 'travel.pdf',
  bytes: Uint8List.fromList(utf8.encode(travelText)),
);

/// One learnable v3 word; two generations merge into one canonical word.
Map<String, Object?> _singleWordChunkMap() {
  return validChunkMap(
    words: [
      validWordMap(
        headword: 'commute',
        definitions: const ['通勤；往返于工作地点'],
        alternateText: 'commutes',
      ),
    ],
  );
}

class _FixedMaterialGateway implements LearningMaterialFileGateway {
  _FixedMaterialGateway(this.next);

  final PickedDeviceFile? next;
  int pickCalls = 0;

  @override
  Future<PickedDeviceFile?> pickLearningMaterialFile() async {
    pickCalls++;
    return next;
  }
}

LlmProfile _profile() {
  return LlmProfile(
    id: 'profile-1',
    spaceId: SpaceId.guest(),
    displayName: '本地模型',
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'http://127.0.0.1:8080',
    endpointPath: '/v1/chat/completions',
    modelId: 'test-model',
    createdAt: flowNow,
    updatedAt: flowNow,
  );
}

/// In-memory library plus a generation service whose reader and generator are
/// fakes, while preview/apply run through the real repository.
class _FlowFixture {
  _FlowFixture() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    clock = FixedLearningClock(flowNow);
    library = FakeLearningLibraryRepository(db);
    uuid = SequentialUuid();
    service = LearningGenerationService(
      reader: FakeLearningMaterialReader(
        extracted: fakeExtractedMaterial(
          travelText,
          kind: LearningMaterialKind.pdf,
          fileName: 'travel.pdf',
        ),
      ),
      chunker: const LearningMaterialChunker(targetChars: 20),
      generator: FakeLearningMaterialGenerator(chunkMap: _singleWordChunkMap()),
      merger: GeneratedPackMerger(library: library),
      uuid: uuid,
      clock: clock,
    );
  }

  late final AppDatabase db;
  late final FixedLearningClock clock;
  late final FakeLearningLibraryRepository library;
  late final SequentialUuid uuid;
  late final LearningGenerationService service;
}

/// Generates and imports one travel pack through the real import path.
Future<LearningGenerationController> _importGeneratedPack(
  _FlowFixture fixture, {
  String fileName = 'travel.pdf',
}) async {
  final service = LearningGenerationService(
    reader: FakeLearningMaterialReader(
      extracted: fakeExtractedMaterial(
        travelText,
        kind: LearningMaterialKind.pdf,
        fileName: fileName,
      ),
    ),
    chunker: const LearningMaterialChunker(targetChars: 20),
    generator: FakeLearningMaterialGenerator(chunkMap: _singleWordChunkMap()),
    merger: GeneratedPackMerger(library: fixture.library),
    uuid: fixture.uuid,
    clock: fixture.clock,
  );
  final controller = LearningGenerationController(
    service: service,
    library: fixture.library,
    onLibraryChanged: () {},
  );
  await controller.start(travelFile());
  await controller.confirmImport();
  return controller;
}

StudyRepository _studyFor(_FlowFixture fixture) {
  return StudyRepository(
    fixture.db,
    clock: fixture.clock,
    library: LearningLibraryRepository(fixture.db, clock: fixture.clock),
  );
}

Future<LearningPlan> _planFor(_FlowFixture fixture) async {
  final library = LearningLibraryRepository(fixture.db, clock: fixture.clock);
  final pack = (await fixture.db.select(fixture.db.learningPacks).get()).first;
  return library.savePlan(
    materialIds: [pack.id],
    languageCode: 'en',
    dailyNewCount: 5,
  );
}

void main() {
  test(
    'second generated import merges canonical words and shares progress',
    () async {
      final fixture = _FlowFixture();
      await _importGeneratedPack(fixture);
      final study = _studyFor(fixture);
      final plan = await _planFor(fixture);
      final frozenDay = await study.loadOrCreateDay(
        plan: plan,
        clock: fixture.clock,
      );
      expect(frozenDay.items, hasLength(1));

      await _importGeneratedPack(fixture);

      final packRows = await fixture.db.select(fixture.db.learningPacks).get();
      expect(packRows, hasLength(2));
      final canonicalRows = await fixture.db
          .select(fixture.db.canonicalWords)
          .get();
      expect(canonicalRows, hasLength(1));
      // The frozen item still points at the same canonical word, so progress is
      // shared across both packs instead of being duplicated or dropped.
      final dailyRows = await fixture.db.select(fixture.db.dailyItems).get();
      expect(dailyRows, hasLength(1));
      expect(dailyRows.single.canonicalWordKey, frozenDay.items.single.wordKey);
    },
  );

  test('generated import does not change the frozen study day', () async {
    final fixture = _FlowFixture();
    await _importGeneratedPack(fixture);
    final study = _studyFor(fixture);
    final plan = await _planFor(fixture);
    final before = await study.loadOrCreateDay(
      plan: plan,
      clock: fixture.clock,
    );
    final beforeIds = before.items.map((item) => item.wordKey).toList();

    await _importGeneratedPack(fixture);

    final after = await study.loadOrCreateDay(plan: plan, clock: fixture.clock);
    expect(after.items.map((item) => item.wordKey).toList(), beforeIds);
  });

  test(
    'imported pack stores only source metadata, not raw material text',
    () async {
      final fixture = _FlowFixture();
      await _importGeneratedPack(fixture);

      final exported = await fixture.library.exportAllJson();

      expect(exported, isNot(contains(travelText)));
      expect(exported, contains('travel.pdf'));
      expect(exported, contains('"kind": "pdf"'));
    },
  );

  test('success refreshes learning caches', () async {
    final fixture = _FlowFixture();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(fixture.db),
        libraryRepositoryProvider.overrideWithValue(fixture.library),
        learningClockProvider.overrideWithValue(fixture.clock),
        learningBootstrapProvider.overrideWith((ref) async {}),
        learningGenerationServiceProvider.overrideWithValue(fixture.service),
      ],
    );
    addTearDown(container.dispose);
    final languagesSubscription = container.listen(
      learningStructuredChatLanguagesProvider,
      (_, __) {},
    );
    addTearDown(languagesSubscription.close);
    final materialsSubscription = container.listen(
      learningResourceMaterialsProvider,
      (_, __) {},
    );
    addTearDown(materialsSubscription.close);

    expect(
      await container.read(learningStructuredChatLanguagesProvider.future),
      isEmpty,
    );
    expect(
      await container.read(learningResourceMaterialsProvider.future),
      isEmpty,
    );
    final staleSessionNotifier = container.read(
      learningSessionProvider.notifier,
    );

    final controller = container.read(
      learningGenerationControllerProvider.notifier,
    );
    await controller.start(travelFile());
    await controller.confirmImport();

    expect(controller.state.phase, LearningGenerationPhase.success);
    await pumpEventQueue();
    final languages = container
        .read(learningStructuredChatLanguagesProvider)
        .requireValue;
    expect(languages.map((language) => language.code), contains('en'));
    final packs = container
        .read(learningResourceMaterialsProvider)
        .requireValue;
    expect(
      packs.map((pack) => pack.id),
      everyElement(startsWith('generated.')),
    );
    expect(packs, hasLength(1));
    final refreshedSessionNotifier = container.read(
      learningSessionProvider.notifier,
    );
    expect(refreshedSessionNotifier, same(staleSessionNotifier));
  });

  testWidgets('full flow imports one pack after confirmation', (tester) async {
    useTallSurface(tester);
    final fixture = _FlowFixture();
    final gateway = _FixedMaterialGateway(travelFile());
    late final ProviderContainer flowContainer;
    final legacyController = LearningGenerationController(
      service: fixture.service,
      library: fixture.library,
      onLibraryChanged: () {},
      cleanupImportedTask: () async {
        // Mirrors the production wiring: leaving the success screen cleans up
        // through the task controller.
        await flowContainer
            .read(learningGenerationTaskControllerProvider.notifier)
            .completeImportedTask();
      },
    );
    final taskStore = FakeLearningGenerationTaskStore();
    final draftStore = InMemoryGeneratedDraftStore();
    final router = GoRouter(
      initialLocation: '/learning/data',
      routes: [
        GoRoute(
          path: '/learning/data',
          builder: (_, __) => const LearningDataScreen(),
        ),
        GoRoute(
          path: '/learning/generate',
          builder: (_, __) => const LearningMaterialSourceScreen(),
        ),
        GoRoute(
          path: '/learning/generate/progress',
          builder: (_, __) => const LearningGenerationTaskProgressScreen(),
        ),
        GoRoute(
          path: '/learning/generate/confirm',
          builder: (_, __) => const GeneratedPackConfirmScreen(),
        ),
        GoRoute(
          path: '/learning/generate/success',
          builder: (_, __) => const Scaffold(body: Text('导入成功页')),
        ),
      ],
    );
    final app = ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(fixture.db),
        libraryRepositoryProvider.overrideWithValue(fixture.library),
        learningClockProvider.overrideWithValue(fixture.clock),
        learningBootstrapProvider.overrideWith((ref) async {}),
        learningGenerationServiceProvider.overrideWithValue(fixture.service),
        learningMaterialFileGatewayProvider.overrideWithValue(gateway),
        learningMaterialReaderProvider.overrideWithValue(
          FakeLearningMaterialReader(
            extracted: fakeExtractedMaterial(
              travelText,
              kind: LearningMaterialKind.pdf,
              fileName: 'travel.pdf',
            ),
          ),
        ),
        learningMaterialChunkerProvider.overrideWithValue(
          const LearningMaterialChunker(targetChars: 20),
        ),
        learningGuestLlmProfileProvider.overrideWith((ref) async => _profile()),
        learningCatalogLanguagesProvider.overrideWith(
          (ref) => Stream.value(const <LearningLanguage>[
            LearningLanguage(code: 'en', name: '英语', nativeName: 'English'),
          ]),
        ),
        learningGenerationTaskStoreProvider.overrideWithValue(taskStore),
        learningGenerationDraftStoreProvider.overrideWithValue(draftStore),
        learningGenerationBackgroundServiceProvider.overrideWith(
          (ref) => InProcessLearningGenerationBackgroundService(
            executor: ScriptedTaskRunnerExecutor(
              store: taskStore,
              reader: FakeLearningMaterialReader(
                extracted: fakeExtractedMaterial(
                  travelText,
                  kind: LearningMaterialKind.pdf,
                  fileName: 'travel.pdf',
                ),
              ),
              chunker: const LearningMaterialChunker(targetChars: 20),
              generatorFactory: (model, apiKey, outputModes) {
                final draft = const ChunkDraftDecoder().decode(
                  _singleWordChunkMap(),
                );
                final word = draft.words.single;
                return FakeLearningMaterialGenerator(
                    chunkMap: _singleWordChunkMap(),
                  )
                  ..onExtractWords = (chunk) {
                    return WordExtraction(
                      title: draft.title,
                      description: draft.description,
                      language: draft.language,
                      words: [ExtractedWord(headword: word.headword)],
                    );
                  }
                  // Both chunks propose the same headword; the scheduler's
                  // cross-chunk dedup keeps the second chunk's word list empty.
                  ..onGenerateWordDraft = (chunk, extracted) {
                    return word;
                  }
                  ..onReviewWord = (chunk, input) {
                    return input;
                  };
              },
            ),
            taskStore: taskStore,
          ),
        ),
        learningGenerationControllerProvider.overrideWith(
          (ref) => legacyController,
        ),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    );

    await tester.pumpWidget(app);
    flowContainer = ProviderScope.containerOf(
      tester.element(find.byType(LearningDataScreen)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('add-resource-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('generate-learning-content')));
    await tester.pumpAndSettle();
    // A single catalog language is auto-selected for generation.
    expect(find.text('已自动选择唯一语言'), findsOneWidget);
    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始生成'));
    // The progress screen shows an indeterminate indicator, so settle in
    // bounded steps until the confirm screen takes over.
    for (
      var step = 0;
      step < 60 && find.text('确认学习资料').evaluate().isEmpty;
      step++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('确认学习资料'), findsOneWidget);

    await tester.tap(find.text('确认导入'));
    // Import runs async; the confirm screen hands over to the success route
    // immediately after the phase flips, with no delayed redirect.
    for (
      var step = 0;
      step < 40 && find.text('导入成功页').evaluate().isEmpty;
      step++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // Let the page transition finish before asserting the old page is gone.
    await tester.pump(const Duration(milliseconds: 400));
    expect(fixture.library.packCount, 1);
    expect(find.text('导入成功页'), findsOneWidget);
    expect(find.text('确认学习资料'), findsNothing);
    // The success screen owns cleanup: the run is only marked imported here.
    for (
      var step = 0;
      step < 40 &&
          taskStore.snapshot?.phase != LearningGenerationTaskPhase.imported;
      step++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(taskStore.snapshot!.phase, LearningGenerationTaskPhase.imported);
    expect(taskStore.snapshot!.readyFileJson, isNotNull);

    // Leaving the success screen is the explicit cleanup point; this harness
    // renders a stub success page, so the leave is driven through the same
    // controller method the real screen calls.
    final container = ProviderScope.containerOf(
      tester.element(find.text('导入成功页')),
    );
    await container
        .read(learningGenerationControllerProvider.notifier)
        .leaveSuccess();
    await tester.pump();
    for (var step = 0; step < 40 && taskStore.snapshot != null; step++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(taskStore.snapshot, isNull);
  });
}
