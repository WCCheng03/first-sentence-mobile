import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide VoiceProfile, ConversationRole, LlmProfile;
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_prompts.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/in_process_learning_generation_background_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/generated_pack_confirm_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_generation_task_progress_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_material_source_screen.dart';
import 'package:first_sentence_mobile/core/io/learning_material_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../support/harness.dart';

import '../../support/learning_generation_background_fakes.dart';
import '../../support/learning_generation_fakes.dart';

class _FixedTxtGateway implements LearningMaterialFileGateway {
  _FixedTxtGateway(this.file);

  final PickedDeviceFile file;

  @override
  Future<PickedDeviceFile?> pickLearningMaterialFile() async => file;
}

LlmProfile _profile() {
  return LlmProfile(
    id: 'profile-1',
    spaceId: SpaceId.guest(),
    displayName: '测试模型',
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'http://127.0.0.1:8080',
    endpointPath: '/v1/chat/completions',
    modelId: 'test-model',
    createdAt: DateTime.utc(2026, 10, 28),
    updatedAt: DateTime.utc(2026, 10, 28),
  );
}

/// Strict extraction output for the two-stage scheduler: one word per chunk.
Map<String, Object?> _extractionMap() {
  return <String, Object?>{
    'title': '旅行选词',
    'description': '从旅行资料提取的学习词表',
    'language': {'code': 'en', 'name': '英语', 'nativeName': 'English'},
    'words': [
      {'headword': 'commute', 'senseHint': null, 'formHint': null},
    ],
  };
}

Map<String, Object?> _wordCoreMap() {
  return <String, Object?>{
    'headword': 'commute',
    'reading': '/kəˈmjuːt/',
    'partOfSpeech': 'verb',
    'definitions': const ['通勤；往返于工作地点'],
    'examples': const [
      {'text': 'She commutes by train.', 'translation': '她乘火车通勤。'},
    ],
    'senseKey': 'commute-sense',
    'baseForm': {'text': 'commute', 'label': '原形'},
    'alternateForms': [
      {'key': 'alternate', 'text': 'commutes', 'label': '其他形式'},
    ],
  };
}

Map<String, Object?> _questionsMap() {
  final word = (oneWordChunkMap()['words']! as List).single as Map;
  return <String, Object?>{'questions': word['questions']};
}

Map<String, Object?> _reviewMap() {
  return <String, Object?>{'verdict': 'ok', 'findings': const []};
}

void main() {
  testWidgets('selecting TXT reaches the confirmation route', (tester) async {
    useTallSurface(tester);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final library = LearningLibraryRepository(db);
    // Component flow for the single word: extract, core, questions, review.
    final llm = ScriptedStructuredLlmClient([
      StructuredLlmResult(value: _extractionMap(), rawText: '{}'),
      StructuredLlmResult(value: _wordCoreMap(), rawText: '{}'),
      StructuredLlmResult(value: _questionsMap(), rawText: '{}'),
      StructuredLlmResult(value: _reviewMap(), rawText: '{}'),
    ]);
    final file = PickedDeviceFile(
      fileName: 'notes.txt',
      bytes: Uint8List.fromList(
        utf8.encode('She commutes to work by train every morning.'),
      ),
    );
    final service = LearningGenerationService(
      reader: DefaultLearningMaterialReader(),
      chunker: const LearningMaterialChunker(targetChars: 1000),
      generator: LearningMaterialGenerator(
        llm: llm,
        space: SpaceId.guest(),
        prompts: const LearningMaterialPrompts(),
        decoder: const ChunkDraftDecoder(),
      ),
      merger: GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: FixedLearningClock(DateTime.utc(2026, 10, 28)),
    );
    final controller = LearningGenerationController(
      service: service,
      library: library,
      onLibraryChanged: () {},
    );
    final taskStore = FakeLearningGenerationTaskStore();
    final draftStore = InMemoryGeneratedDraftStore();
    final router = GoRouter(
      initialLocation: '/learning/generate',
      routes: [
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
          builder: (_, __) =>
              const Scaffold(body: Center(child: Text('确认学习资料'))),
        ),
      ],
    );
    final app = ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        libraryRepositoryProvider.overrideWithValue(library),
        learningGenerationServiceProvider.overrideWithValue(service),
        learningMaterialFileGatewayProvider.overrideWithValue(
          _FixedTxtGateway(file),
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
              reader: DefaultLearningMaterialReader(),
              generatorFactory: (model, apiKey, outputModes) =>
                  LearningMaterialGenerator(
                    llm: llm,
                    space: SpaceId.guest(),
                    prompts: const LearningMaterialPrompts(),
                    decoder: const ChunkDraftDecoder(),
                    outputModes: outputModes,
                  ),
            ),
            taskStore: taskStore,
          ),
        ),
        learningGenerationControllerProvider.overrideWith((ref) => controller),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    // A single catalog language is auto-selected for generation.
    expect(find.text('已自动选择唯一语言'), findsOneWidget);
    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始生成'));

    for (
      var step = 0;
      step < 40 && find.text('确认学习资料').evaluate().isEmpty;
      step++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('确认学习资料'), findsOneWidget);
    expect(llm.calls, 4);

    // Flush the debounced ready-draft autosave before the widget tree and
    // provider container are torn down.
    await tester.pump(const Duration(milliseconds: 600));
  });

  test('real TXT decoding reaches the generator and creates a draft', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final library = LearningLibraryRepository(db);
    final llm = ScriptedStructuredLlmClient([
      StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
      StructuredLlmResult(value: oneWordChunkMap(), rawText: '{}'),
    ]);
    final service = LearningGenerationService(
      reader: DefaultLearningMaterialReader(),
      chunker: const LearningMaterialChunker(targetChars: 1000),
      generator: LearningMaterialGenerator(
        llm: llm,
        space: SpaceId.guest(),
        prompts: const LearningMaterialPrompts(),
        decoder: const ChunkDraftDecoder(),
      ),
      merger: GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: FixedLearningClock(DateTime.utc(2026, 10, 28)),
    );
    final controller = LearningGenerationController(
      service: service,
      library: library,
      onLibraryChanged: () {},
    );
    addTearDown(controller.dispose);

    await controller.start(
      PickedDeviceFile(
        fileName: 'notes.txt',
        bytes: Uint8List.fromList(
          utf8.encode('She commutes to work by train every morning.'),
        ),
      ),
    );

    expect(llm.calls, 2);
    expect(controller.state.phase, LearningGenerationPhase.ready);
    expect(controller.state.draft, isNotNull);
    expect(controller.state.draft!.file.packs.single.words, isNotEmpty);
  });

  testWidgets('one malformed word does not block the rest of the pack', (
    tester,
  ) async {
    final harness = await _runResilientGeneration(
      tester,
      words: const [
        ResilientWordScript(
          'commute',
          core: [
            ResilientOutputFormat.invalidJson,
            ResilientOutputFormat.invalidJson,
            ResilientOutputFormat.schemaInvalid,
          ],
        ),
        ResilientWordScript('reservation'),
      ],
    );

    expect(find.byType(GeneratedPackConfirmScreen), findsOneWidget);
    expect(find.text('已跳过 1 个词'), findsOneWidget);
    expect(find.text('commute'), findsNothing);
    expect(find.text('reservation'), findsOneWidget);
    expect(harness.taskStore.snapshot!.skippedWords.single.headword, 'commute');
  });

  testWidgets(
    'invalidJson and schemaInvalid recover through component ladder',
    (tester) async {
      final harness = await _runResilientGeneration(
        tester,
        words: const [
          ResilientWordScript(
            'commute',
            core: [
              ResilientOutputFormat.invalidJson,
              ResilientOutputFormat.valid,
            ],
          ),
          ResilientWordScript(
            'reservation',
            core: [
              ResilientOutputFormat.invalidJson,
              ResilientOutputFormat.invalidJson,
              ResilientOutputFormat.valid,
            ],
          ),
          ResilientWordScript(
            'station',
            questions: [
              ResilientOutputFormat.schemaInvalid,
              ResilientOutputFormat.valid,
            ],
          ),
        ],
      );

      expect(find.byType(GeneratedPackConfirmScreen), findsOneWidget);
      expect(find.byKey(const Key('skipped-words-banner')), findsNothing);
      expect(find.text('commute'), findsOneWidget);
      expect(find.text('reservation'), findsOneWidget);
      expect(find.text('station'), findsOneWidget);
      expect(harness.taskStore.snapshot!.skippedWords, isEmpty);
      final prompts = harness.llm.messages
          .map(
            (messages) => messages.map((message) => message.content).join('\n'),
          )
          .join('\n');
      expect(prompts, contains('<validation_errors>'));
      expect(prompts, contains('{"unclosed":'));
    },
  );

  testWidgets('below-threshold generation can be backfilled from progress', (
    tester,
  ) async {
    final harness = await _runResilientGeneration(
      tester,
      words: const [
        ResilientWordScript(
          'reservation',
          core: [
            ResilientOutputFormat.invalidJson,
            ResilientOutputFormat.invalidJson,
            ResilientOutputFormat.schemaInvalid,
          ],
        ),
        ResilientWordScript(
          'station',
          core: [
            ResilientOutputFormat.schemaInvalid,
            ResilientOutputFormat.schemaInvalid,
            ResilientOutputFormat.invalidJson,
          ],
        ),
        ResilientWordScript(
          'ticket',
          core: [
            ResilientOutputFormat.invalidJson,
            ResilientOutputFormat.schemaInvalid,
            ResilientOutputFormat.invalidJson,
          ],
        ),
        ResilientWordScript('commute'),
      ],
    );

    expect(find.textContaining('生成词数不足一半，任务已暂停'), findsOneWidget);
    expect(find.textContaining('3 个词、0 段未纳入资料包'), findsOneWidget);

    await _tapAndRecoverBackfill(
      tester,
      harness,
      words: const [
        ResilientWordScript('reservation'),
        ResilientWordScript('station'),
        ResilientWordScript('ticket'),
      ],
    );

    expect(find.byType(GeneratedPackConfirmScreen), findsOneWidget);
    expect(find.text('reservation'), findsOneWidget);
    expect(find.text('station'), findsOneWidget);
    expect(find.text('ticket'), findsOneWidget);
    expect(find.byKey(const Key('skipped-words-banner')), findsNothing);
  });
}

class _ResilientHarness {
  _ResilientHarness({required this.llm, required this.taskStore});

  final ResilientScriptedLlmClient llm;
  final FakeLearningGenerationTaskStore taskStore;
}

Future<_ResilientHarness> _runResilientGeneration(
  WidgetTester tester, {
  required List<ResilientWordScript> words,
}) async {
  useTallSurface(tester);
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final library = LearningLibraryRepository(db);
  final file = PickedDeviceFile(
    fileName: 'notes.txt',
    bytes: Uint8List.fromList(
      utf8.encode(words.map((word) => word.headword).join(' ')),
    ),
  );
  final llm = ResilientScriptedLlmClient(
    resilientComponentResults(words: words),
  );
  final service = LearningGenerationService(
    reader: DefaultLearningMaterialReader(),
    chunker: const LearningMaterialChunker(targetChars: 1000),
    generator: LearningMaterialGenerator(
      llm: llm,
      space: SpaceId.guest(),
      prompts: const LearningMaterialPrompts(),
      decoder: const ChunkDraftDecoder(),
    ),
    merger: GeneratedPackMerger(library: library),
    uuid: SequentialUuid(),
    clock: FixedLearningClock(DateTime.utc(2026, 10, 28)),
  );
  final controller = LearningGenerationController(
    service: service,
    library: library,
    onLibraryChanged: () {},
  );
  final taskStore = FakeLearningGenerationTaskStore();
  final draftStore = InMemoryGeneratedDraftStore();
  final background = InProcessLearningGenerationBackgroundService(
    executor: ScriptedTaskRunnerExecutor(
      store: taskStore,
      reader: DefaultLearningMaterialReader(),
      generatorFactory: (model, apiKey, outputModes) =>
          LearningMaterialGenerator(
            llm: llm,
            space: SpaceId.guest(),
            prompts: const LearningMaterialPrompts(),
            decoder: const ChunkDraftDecoder(),
            outputModes: outputModes,
          ),
    ),
    taskStore: taskStore,
  );
  addTearDown(background.dispose);
  final router = GoRouter(
    initialLocation: '/learning/generate',
    routes: [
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
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        libraryRepositoryProvider.overrideWithValue(library),
        learningGenerationServiceProvider.overrideWithValue(service),
        learningMaterialFileGatewayProvider.overrideWithValue(
          _FixedTxtGateway(file),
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
          (ref) => background,
        ),
        learningGenerationControllerProvider.overrideWith((ref) => controller),
      ],
      child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('pick-learning-material')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('开始生成'));
  await _pumpUntilResilient(
    tester,
    () =>
        find.byType(GeneratedPackConfirmScreen).evaluate().isNotEmpty ||
        find.textContaining('生成词数不足一半，任务已暂停').evaluate().isNotEmpty,
  );
  await tester.pump(const Duration(milliseconds: 600));
  return _ResilientHarness(llm: llm, taskStore: taskStore);
}

Future<void> _tapAndRecoverBackfill(
  WidgetTester tester,
  _ResilientHarness harness, {
  required List<ResilientWordScript> words,
}) async {
  harness.llm.enqueue(
    resilientComponentResults(words: words, includeExtraction: false),
  );
  await tester.tap(find.byKey(const Key('retry-skipped-words')));
  await _pumpUntilResilient(
    tester,
    () => find.byType(GeneratedPackConfirmScreen).evaluate().isNotEmpty,
  );
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _pumpUntilResilient(
  WidgetTester tester,
  bool Function() done, {
  int steps = 80,
}) async {
  for (var step = 0; step < steps && !done(); step++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
