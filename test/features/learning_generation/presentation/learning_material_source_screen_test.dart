import 'dart:async';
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
import 'package:first_sentence_mobile/core/io/transfer_file_limits.dart';
import 'package:first_sentence_mobile/core/state/app_data_change.dart';
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/generation_source_matcher.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_preflight.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/generation_preferences_repository.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_generation_task_progress_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/learning_material_source_screen.dart';
import 'package:first_sentence_mobile/features/learning_generation/presentation/widgets/generation_source_match_sheet.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_background_fakes.dart';
import '../../../support/learning_generation_fakes.dart';

class _RecordingLearningMaterialFileGateway
    implements LearningMaterialFileGateway {
  _RecordingLearningMaterialFileGateway(this.next);

  final PickedDeviceFile? next;
  int pickCalls = 0;

  @override
  Future<PickedDeviceFile?> pickLearningMaterialFile() async {
    pickCalls++;
    return next;
  }
}

class _OversizedLearningMaterialFileGateway
    implements LearningMaterialFileGateway {
  @override
  Future<PickedDeviceFile?> pickLearningMaterialFile() {
    throw const TransferFileTooLargeException(
      fileName: 'large.pdf',
      byteLength: maxLearningMaterialFileBytes + 1,
      maxBytes: maxLearningMaterialFileBytes,
    );
  }
}

class _FakeGenerationPreferencesRepository
    implements GenerationPreferencesRepository {
  _FakeGenerationPreferencesRepository(this.value);

  bool value;
  int readCalls = 0;
  int writeCalls = 0;
  int clearCalls = 0;

  @override
  Future<bool> readNetworkAutoRetryEnabled() async {
    readCalls++;
    return value;
  }

  @override
  Future<void> writeNetworkAutoRetryEnabled(bool enabled) async {
    writeCalls++;
    value = enabled;
  }

  @override
  Future<void> clear() async {
    clearCalls++;
    value = true;
  }
}

class _FakeGenerationSourceMatcher implements GenerationSourceMatcher {
  _FakeGenerationSourceMatcher([this.candidate]);

  @override
  LearningLibraryRepository get library => throw UnimplementedError();

  GeneratedSourceCandidate? candidate;
  int findCalls = 0;
  LearningGenerationPreflightResult? lastPreflight;
  LearningLanguage? lastLanguage;
  LearningGenerationTaskSnapshot? lastActiveTask;

  @override
  Future<GeneratedSourceCandidate?> find({
    required LearningGenerationPreflightResult preflight,
    required LearningLanguage language,
    required LearningGenerationTaskSnapshot? activeTask,
  }) async {
    findCalls++;
    lastPreflight = preflight;
    lastLanguage = language;
    lastActiveTask = activeTask;
    return candidate;
  }
}

class _DelayedLearningMaterialReader implements LearningMaterialReader {
  _DelayedLearningMaterialReader(this.extracted);

  final ExtractedLearningMaterial extracted;
  final Completer<ExtractedLearningMaterial> _completer =
      Completer<ExtractedLearningMaterial>();
  int calls = 0;

  void complete() => _completer.complete(extracted);

  @override
  Future<ExtractedLearningMaterial> read(PickedDeviceFile file) {
    calls++;
    return _completer.future;
  }
}

class _GatedLearningMaterialFileGateway implements LearningMaterialFileGateway {
  _GatedLearningMaterialFileGateway(this.next);

  final PickedDeviceFile next;
  final Completer<PickedDeviceFile?> _completer =
      Completer<PickedDeviceFile?>();
  int calls = 0;

  void complete() => _completer.complete(next);

  @override
  Future<PickedDeviceFile?> pickLearningMaterialFile() {
    calls++;
    return _completer.future;
  }
}

class _RecordingGenerationController extends LearningGenerationController {
  _RecordingGenerationController(AppDatabase database)
    : super(
        service: LearningGenerationService(
          reader: FakeLearningMaterialReader(
            extracted: fakeExtractedMaterial('She commutes by train.'),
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

  int startCalls = 0;
  PickedDeviceFile? lastStartedFile;
  LearningLanguage? lastStartedLanguage;

  @override
  Future<void> start(
    PickedDeviceFile file, {
    LearningLanguage? language,
  }) async {
    startCalls++;
    lastStartedFile = file;
    lastStartedLanguage = language;
  }
}

const LearningLanguage _english = LearningLanguage(
  code: 'en',
  name: '英语',
  nativeName: 'English',
);

const LearningLanguage _japanese = LearningLanguage(
  code: 'ja',
  name: '日语',
  nativeName: '日本語',
);

Future<void> _chooseEnglish(WidgetTester tester) async {
  final button = find.byKey(const Key('generate-learning-language'));
  if (button.evaluate().isEmpty) {
    return;
  }
  await tester.tap(find.byKey(const Key('generate-learning-language')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('learning-language-option-en')));
  await tester.pumpAndSettle();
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
    createdAt: DateTime.utc(2026, 10, 27),
    updatedAt: DateTime.utc(2026, 10, 27),
  );
}

PickedDeviceFile _pickableFile() {
  return PickedDeviceFile(
    fileName: 'notes.txt',
    bytes: Uint8List.fromList('She commutes by train.'.codeUnits),
  );
}

Widget _sourceHarness({
  required _RecordingGenerationController controller,
  LlmProfile? activeProfile,
  LearningMaterialFileGateway? gateway,
  FakeLearningGenerationTaskController? taskController,
  LearningMaterialReader? reader,
  LearningMaterialChunker chunker = const LearningMaterialChunker(
    targetChars: 12,
    maxChars: 12,
    overlapChars: 0,
  ),
  GenerationPreferencesRepository? preferencesRepository,
  GenerationSourceMatcher? sourceMatcher,
  List<LearningLanguage> languages = const [_english],
}) {
  final preferences =
      preferencesRepository ?? _FakeGenerationPreferencesRepository(true);
  final matcher = sourceMatcher ?? _FakeGenerationSourceMatcher();
  final activeTaskController =
      taskController ?? FakeLearningGenerationTaskController();
  if (taskController == null) {
    addTearDown(activeTaskController.background.dispose);
  }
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
        path: '/learning/data',
        builder: (_, __) => const Scaffold(body: Text('数据管理页')),
      ),
      GoRoute(
        path: '/local-ai/settings',
        builder: (_, __) =>
            const Scaffold(body: Center(child: Text('/local-ai/settings'))),
      ),
      GoRoute(
        path: '/learning/data/languages',
        builder: (_, __) => const Scaffold(body: Center(child: Text('语言管理页'))),
      ),
    ],
  );
  return ProviderScope(
    overrides: [
      learningGuestLlmProfileProvider.overrideWith((ref) async {
        ref.watch(appDataRevisionProvider);
        return activeProfile;
      }),
      learningCatalogLanguagesProvider.overrideWith(
        (ref) => Stream.value(languages),
      ),
      learningMaterialFileGatewayProvider.overrideWithValue(
        gateway ?? _RecordingLearningMaterialFileGateway(null),
      ),
      learningMaterialReaderProvider.overrideWithValue(
        reader ??
            FakeLearningMaterialReader(
              extracted: fakeExtractedMaterial('She commutes by train.'),
            ),
      ),
      learningMaterialChunkerProvider.overrideWithValue(chunker),
      generationPreferencesRepositoryProvider.overrideWithValue(preferences),
      generationSourceMatcherProvider.overrideWithValue(matcher),
      learningGenerationControllerProvider.overrideWith((ref) => controller),
      learningGenerationTaskControllerProvider.overrideWith(
        (ref) => activeTaskController,
      ),
    ],
    child: MaterialApp.router(theme: buildAppTheme(), routerConfig: router),
  );
}

Future<(_RecordingGenerationController, FakeLearningGenerationTaskController)>
_confirmConsent(
  WidgetTester tester, {
  FakeLearningGenerationTaskController? taskController,
  LearningMaterialReader? reader,
  GenerationPreferencesRepository? preferencesRepository,
  GenerationSourceMatcher? sourceMatcher,
  List<LearningLanguage> languages = const [_english],
}) async {
  final database = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(database.close);
  final controller = _RecordingGenerationController(database);
  final activeTaskController =
      taskController ?? FakeLearningGenerationTaskController();
  addTearDown(activeTaskController.background.dispose);
  final gateway = _RecordingLearningMaterialFileGateway(_pickableFile());
  await tester.pumpWidget(
    _sourceHarness(
      controller: controller,
      activeProfile: _profile(),
      gateway: gateway,
      taskController: activeTaskController,
      reader: reader,
      preferencesRepository: preferencesRepository,
      sourceMatcher: sourceMatcher,
      languages: languages,
    ),
  );
  await tester.pumpAndSettle();

  await _chooseEnglish(tester);
  await tester.tap(find.byKey(const Key('pick-learning-material')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('开始生成'));
  await tester.pump();
  return (controller, activeTaskController);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxPumps = 40,
}) async {
  for (var pump = 0; pump < maxPumps; pump++) {
    if (condition()) {
      return;
    }
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(condition(), isTrue);
}

void main() {
  testWidgets('local extraction completes before any generation call', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final reader = FakeLearningMaterialReader(
      extracted: fakeExtractedMaterial('She commutes by train.'),
    );
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);
    final gateway = _RecordingLearningMaterialFileGateway(_pickableFile());

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: gateway,
        reader: reader,
        taskController: taskController,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();

    expect(reader.calls, 1);
    expect(taskController.startCalls, 0);
    expect(find.text('开始生成前请确认'), findsOneWidget);
  });

  testWidgets('consent shows local counts, request bounds and retry switch', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);
    final preferences = _FakeGenerationPreferencesRepository(true);

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: _RecordingLearningMaterialFileGateway(_pickableFile()),
        taskController: taskController,
        preferencesRepository: preferences,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();

    expect(find.textContaining('本地提取字符数：22'), findsOneWidget);
    expect(find.textContaining('分段数：2'), findsOneWidget);
    expect(find.textContaining('至少 2 次模型请求'), findsOneWidget);
    // The rationale copy describes the two-stage pipeline, not the old
    // per-chunk draft flow (2Y/8Y/9Y).
    expect(find.textContaining('每段 1 次提取单词'), findsOneWidget);
    expect(find.textContaining('极端上限约 124 次'), findsOneWidget);
    expect(
      find.textContaining('开启自动重试：每段 1 次提取 + 20 词 × 生成与校对'),
      findsOneWidget,
    );
    // The ceiling excludes inline output-repair calls, so the copy says so
    // for both the with-retry and no-retry ceilings (one consent Text).
    expect(find.textContaining('不含输出修复重试'), findsOneWidget);
    expect(find.textContaining('关闭自动重试时约 82 次'), findsOneWidget);
    expect(find.textContaining('每段 1 次提取 + 20 词 × 生成与校对；'), findsOneWidget);
    expect(find.textContaining('2Y'), findsNothing);
    expect(find.textContaining('8Y'), findsNothing);
    expect(find.textContaining('9Y'), findsNothing);
    expect(find.textContaining('400/422'), findsOneWidget);
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const Key('network-auto-retry-switch')),
          )
          .value,
      isTrue,
    );
    expect(taskController.startCalls, 0);
  });

  testWidgets('auto-retry preference is saved and reused', (tester) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);
    final preferences = _FakeGenerationPreferencesRepository(true);

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: _RecordingLearningMaterialFileGateway(_pickableFile()),
        taskController: taskController,
        preferencesRepository: preferences,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('network-auto-retry-switch')));
    await tester.pumpAndSettle();

    expect(preferences.value, isFalse);
    expect(preferences.writeCalls, greaterThan(0));

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const Key('network-auto-retry-switch')),
          )
          .value,
      isFalse,
    );
    expect(taskController.startCalls, 0);
  });

  testWidgets('confirmed consent starts with the selected retry policy', (
    tester,
  ) async {
    final preferences = _FakeGenerationPreferencesRepository(false);
    final (_, taskController) = await _confirmConsent(
      tester,
      preferencesRepository: preferences,
    );
    await tester.pumpAndSettle();

    expect(taskController.startCalls, 1);
    expect(taskController.startedRetryPolicy?.networkAutoRetryEnabled, isFalse);
  });

  testWidgets('local preparation can be cancelled without starting', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final reader = _DelayedLearningMaterialReader(
      fakeExtractedMaterial('She commutes by train.'),
    );
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: _RecordingLearningMaterialFileGateway(_pickableFile()),
        reader: reader,
        taskController: taskController,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pump();

    expect(find.text('正在本地准备资料…'), findsOneWidget);
    expect(reader.calls, 1);
    expect(taskController.startCalls, 0);

    await tester.tap(find.byKey(const Key('cancel-local-preparation')));
    await tester.pump();
    reader.complete();
    await tester.pumpAndSettle();

    expect(find.text('开始生成前请确认'), findsNothing);
    expect(taskController.startCalls, 0);
  });

  testWidgets('file reading is visible before the consent sheet', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final gateway = _GatedLearningMaterialFileGateway(_pickableFile());

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pump();

    expect(find.text('正在读取所选文件…'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('pick-learning-material')))
          .onPressed,
      isNull,
    );

    gateway.complete();
    await tester.pumpAndSettle();

    expect(find.text('正在读取所选文件…'), findsNothing);
    expect(find.text('开始生成前请确认'), findsOneWidget);
  });

  testWidgets('existing source opens by default without starting', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);
    final matcher = _FakeGenerationSourceMatcher(
      GeneratedSourceCandidate(
        type: GeneratedSourceCandidateType.importedPack,
        packId: 'pack-1',
        title: '已有词集',
        createdAt: DateTime.utc(2026, 10, 27, 8),
      ),
    );

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: _RecordingLearningMaterialFileGateway(_pickableFile()),
        taskController: taskController,
        sourceMatcher: matcher,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await _pumpUntil(tester, () => find.text('已有学习资料').evaluate().isNotEmpty);
    await tester.pumpAndSettle();

    expect(find.text('已有学习资料'), findsOneWidget);
    expect(find.text('已有词集'), findsOneWidget);
    expect(find.byKey(const Key('source-match-open-existing')), findsOneWidget);
    expect(find.byKey(const Key('source-match-regenerate')), findsOneWidget);
    expect(taskController.startCalls, 0);

    await tester.tap(find.byKey(const Key('source-match-open-existing')));
    await _pumpUntil(tester, () => find.text('数据管理页').evaluate().isNotEmpty);

    expect(find.text('数据管理页'), findsOneWidget);
    expect(taskController.startCalls, 0);
    expect(matcher.findCalls, 1);
  });

  testWidgets('explicit regenerate proceeds to consent with a warning', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);
    final matcher = _FakeGenerationSourceMatcher(
      GeneratedSourceCandidate(
        type: GeneratedSourceCandidateType.readyDraft,
        taskId: 'task-1',
        title: '待确认词集',
        createdAt: DateTime.utc(2026, 10, 27, 8),
      ),
    );

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: _RecordingLearningMaterialFileGateway(_pickableFile()),
        taskController: taskController,
        sourceMatcher: matcher,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await _pumpUntil(tester, () => find.text('待确认草稿').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.text('待确认草稿'), findsOneWidget);

    await tester.tap(find.byKey(const Key('source-match-regenerate')));
    await _pumpUntil(tester, () => find.text('开始生成前请确认').evaluate().isNotEmpty);
    await tester.pumpAndSettle();

    expect(find.text('开始生成前请确认'), findsOneWidget);
    expect(find.textContaining('会新增资料包'), findsOneWidget);
    expect(taskController.startCalls, 0);
  });

  testWidgets('a second alreadyActive after discard still requires a choice', (
    tester,
  ) async {
    final taskController = FakeLearningGenerationTaskController()
      ..nextStartResult = LearningGenerationStartResult.alreadyActive;

    await _confirmConsent(tester, taskController: taskController);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('已有进行中的生成任务'), findsOneWidget);

    await tester.tap(find.byKey(const Key('active-task-discard')));
    await _pumpUntil(
      tester,
      () =>
          taskController.startCalls == 2 &&
          find.text('已有进行中的生成任务').evaluate().length == 1,
    );

    expect(taskController.discardCalls, 1);
    expect(taskController.startCalls, 2);
    expect(find.text('已有进行中的生成任务'), findsOneWidget);
    expect(find.byKey(const Key('active-task-continue')), findsOneWidget);
    expect(find.byKey(const Key('active-task-discard')), findsOneWidget);
  });

  testWidgets('source match sheet exposes all candidate labels', (
    tester,
  ) async {
    Future<void> showCandidate(GeneratedSourceCandidate candidate) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  GenerationSourceMatchSheet.show(context, candidate),
              child: const Text('show'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('show'));
      await tester.pumpAndSettle();
    }

    await showCandidate(
      GeneratedSourceCandidate(
        type: GeneratedSourceCandidateType.activeTask,
        taskId: 'task-1',
        title: '运行中的词集',
        createdAt: DateTime.utc(2026, 10, 27, 8),
      ),
    );
    expect(find.text('正在生成的任务'), findsOneWidget);
    expect(find.textContaining('2026-'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    await showCandidate(
      GeneratedSourceCandidate(
        type: GeneratedSourceCandidateType.readyDraft,
        taskId: 'task-2',
        title: '待确认词集',
        createdAt: DateTime.utc(2026, 10, 27, 9),
      ),
    );
    expect(find.text('待确认草稿'), findsOneWidget);
  });

  testWidgets('single language generation auto-selects the target', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);

    await tester.pumpWidget(
      _sourceHarness(controller: controller, activeProfile: _profile()),
    );
    await tester.pumpAndSettle();

    expect(find.text('英语 (en)'), findsOneWidget);
    expect(find.text('已自动选择唯一语言'), findsOneWidget);
    expect(find.byKey(const Key('pick-learning-material')), findsOneWidget);
    final pickButton = tester.widget<FilledButton>(
      find.byKey(const Key('pick-learning-material')),
    );
    expect(pickButton.onPressed, isNotNull);
  });

  testWidgets('multiple language generation still requires selection', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        languages: const [_english, _japanese],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('generate-learning-language')), findsOneWidget);
    expect(find.text('已自动选择唯一语言'), findsNothing);
    final before = tester.widget<FilledButton>(
      find.byKey(const Key('pick-learning-material')),
    );
    expect(before.onPressed, isNull);

    await _chooseEnglish(tester);
    final after = tester.widget<FilledButton>(
      find.byKey(const Key('pick-learning-material')),
    );
    expect(after.onPressed, isNotNull);
  });

  testWidgets('source screen sends user to settings when no model exists', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);

    await tester.pumpWidget(
      _sourceHarness(controller: controller, activeProfile: null),
    );
    await tester.pumpAndSettle();

    expect(find.text('请先配置文本模型'), findsOneWidget);
    expect(find.text('前往 AI 服务设置'), findsOneWidget);
    expect(find.byKey(const Key('pick-learning-material')), findsNothing);
  });

  testWidgets('source screen shows supported types, privacy copy and model', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);

    await tester.pumpWidget(
      _sourceHarness(controller: controller, activeProfile: _profile()),
    );
    await tester.pumpAndSettle();

    expect(find.text('支持 PDF、TXT 和 Markdown 文件'), findsOneWidget);
    expect(find.text('文件内容会发送给当前文本模型。'), findsOneWidget);
    expect(find.text('文件内容仅用于生成学习资料'), findsNothing);
    expect(find.textContaining('只显示语言管理中已有'), findsNothing);
    expect(find.textContaining('本地模型'), findsOneWidget);
    expect(find.byKey(const Key('generate-learning-language')), findsNothing);
    expect(find.text('已自动选择唯一语言'), findsOneWidget);
    expect(find.byKey(const Key('pick-learning-material')), findsOneWidget);
    final pickButton = tester.widget<FilledButton>(
      find.byKey(const Key('pick-learning-material')),
    );
    expect(pickButton.onPressed, isNotNull);
  });

  testWidgets('picking a file shows consent before generation', (tester) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final gateway = _RecordingLearningMaterialFileGateway(_pickableFile());

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    await _chooseEnglish(tester);
    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();

    expect(find.textContaining('文件内容将发送给当前文本模型'), findsOneWidget);
    expect(find.text('文件类型：TXT'), findsOneWidget);
    expect(find.textContaining('文件大小：'), findsOneWidget);
    expect(find.textContaining('可能产生费用'), findsOneWidget);
    expect(find.text('目标语言：英语 (en)'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.textContaining('敏感个人信息'),
      ),
      findsOneWidget,
    );
    expect(find.text('开始生成'), findsOneWidget);
    expect(controller.startCalls, 0);
  });

  testWidgets('consent sheet shows the current model display name', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final gateway = _RecordingLearningMaterialFileGateway(_pickableFile());

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: gateway,
      ),
    );
    await tester.pumpAndSettle();

    await _chooseEnglish(tester);
    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('当前模型：本地模型'),
      ),
      findsOneWidget,
    );
    expect(controller.startCalls, 0);
  });

  testWidgets('oversized learning materials show the size limit message', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: _OversizedLearningMaterialFileGateway(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        learningGenerationSafeMessage(
          LearningGenerationFailureKind.fileTooLarge,
        ),
      ),
      findsOneWidget,
    );
    expect(controller.startCalls, 0);
  });

  testWidgets('started task routes to the task progress screen', (
    tester,
  ) async {
    final (controller, taskController) = await _confirmConsent(tester);
    await tester.pumpAndSettle();

    expect(controller.startCalls, 0);
    expect(taskController.startCalls, 1);
    expect(taskController.startedFile?.fileName, 'notes.txt');
    expect(taskController.startedProfile?.id, 'profile-1');
    expect(taskController.startedLanguage?.code, 'en');
    // Navigating straight to progress is the feedback; no duplicate snackbar.
    expect(find.byType(LearningGenerationTaskProgressScreen), findsOneWidget);
  });

  testWidgets('starting state stays visible until task start completes', (
    tester,
  ) async {
    final taskController = FakeLearningGenerationTaskController()
      ..startGate = Completer<void>();

    await _confirmConsent(tester, taskController: taskController);
    await tester.pump();

    expect(find.text('正在启动生成任务…'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('pick-learning-material')))
          .onPressed,
      isNull,
    );
    expect(find.byType(LearningGenerationTaskProgressScreen), findsNothing);

    taskController.startGate!.complete();
    await tester.pumpAndSettle();

    expect(find.text('正在启动生成任务…'), findsNothing);
    expect(find.byType(LearningGenerationTaskProgressScreen), findsOneWidget);
  });

  testWidgets('model refresh while consent is open does not drop the start', (
    tester,
  ) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: _RecordingLearningMaterialFileGateway(_pickableFile()),
        taskController: taskController,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();
    expect(find.text('开始生成前请确认'), findsOneWidget);

    AppDataChangeBus.instance.notify();
    await tester.pump();
    expect(find.text('正在检查模型配置…'), findsNothing);
    expect(find.text('开始生成前请确认'), findsOneWidget);

    await tester.tap(find.text('开始生成'));
    await tester.pumpAndSettle();

    expect(taskController.startCalls, 1);
    expect(find.byType(LearningGenerationTaskProgressScreen), findsOneWidget);
  });

  testWidgets('failed start shows a safe message and stays on the source', (
    tester,
  ) async {
    final taskController = FakeLearningGenerationTaskController()
      ..nextStartResult = LearningGenerationStartResult.failed;

    await _confirmConsent(tester, taskController: taskController);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(taskController.startCalls, 1);
    expect(find.byType(LearningGenerationTaskProgressScreen), findsNothing);
    expect(find.text('发生未知错误，请稍后重试'), findsOneWidget);
    expect(find.text('从文件生成学习资料'), findsOneWidget);
  });

  testWidgets('active task shows an explicit continue or discard choice', (
    tester,
  ) async {
    final taskController = FakeLearningGenerationTaskController()
      ..nextStartResult = LearningGenerationStartResult.alreadyActive;

    await _confirmConsent(tester, taskController: taskController);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(taskController.startCalls, 1);
    expect(taskController.discardCalls, 0);
    expect(find.text('已有进行中的生成任务'), findsOneWidget);
    expect(find.byKey(const Key('active-task-continue')), findsOneWidget);
    expect(find.byKey(const Key('active-task-discard')), findsOneWidget);

    await tester.tap(find.byKey(const Key('active-task-continue')));
    await _pumpUntil(
      tester,
      () => find
          .byType(LearningGenerationTaskProgressScreen)
          .evaluate()
          .isNotEmpty,
    );

    expect(taskController.discardCalls, 0);
    expect(taskController.startCalls, 1);
    expect(find.byType(LearningGenerationTaskProgressScreen), findsOneWidget);
  });

  testWidgets(
    'discard choice abandons the active task and starts the new one',
    (tester) async {
      final taskController = FakeLearningGenerationTaskController()
        ..nextStartResult = LearningGenerationStartResult.alreadyActive;

      await _confirmConsent(tester, taskController: taskController);
      await _pumpUntil(
        tester,
        () => find.text('已有进行中的生成任务').evaluate().isNotEmpty,
      );

      taskController.nextStartResult = LearningGenerationStartResult.started;
      await tester.tap(find.byKey(const Key('active-task-discard')));
      await _pumpUntil(
        tester,
        () => find
            .byType(LearningGenerationTaskProgressScreen)
            .evaluate()
            .isNotEmpty,
      );

      expect(taskController.discardCalls, 1);
      expect(taskController.startCalls, 2);
      expect(find.byType(LearningGenerationTaskProgressScreen), findsOneWidget);
    },
  );

  testWidgets('cancelling the active-task choice keeps the source screen', (
    tester,
  ) async {
    final taskController = FakeLearningGenerationTaskController()
      ..nextStartResult = LearningGenerationStartResult.alreadyActive;

    await _confirmConsent(tester, taskController: taskController);
    await _pumpUntil(
      tester,
      () => find.text('已有进行中的生成任务').evaluate().isNotEmpty,
    );

    await tester.tap(find.byKey(const Key('active-task-cancel')));
    await _pumpUntil(
      tester,
      () =>
          find
              .byType(LearningGenerationTaskProgressScreen)
              .evaluate()
              .isEmpty &&
          find.text('从文件生成学习资料').evaluate().isNotEmpty,
    );

    expect(taskController.startCalls, 1);
    expect(taskController.discardCalls, 0);
    expect(find.byType(LearningGenerationTaskProgressScreen), findsNothing);
    expect(find.text('从文件生成学习资料'), findsOneWidget);
  });

  testWidgets('cancelling consent does not start generation', (tester) async {
    final database = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(database.close);
    final controller = _RecordingGenerationController(database);
    final taskController = FakeLearningGenerationTaskController();
    addTearDown(taskController.background.dispose);
    final gateway = _RecordingLearningMaterialFileGateway(_pickableFile());

    await tester.pumpWidget(
      _sourceHarness(
        controller: controller,
        activeProfile: _profile(),
        gateway: gateway,
        taskController: taskController,
      ),
    );
    await tester.pumpAndSettle();

    await _chooseEnglish(tester);
    await tester.tap(find.byKey(const Key('pick-learning-material')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(controller.startCalls, 0);
    expect(taskController.startCalls, 0);
  });
}
