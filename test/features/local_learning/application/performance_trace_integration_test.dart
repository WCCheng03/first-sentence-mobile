import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/core/diagnostics/diagnostics_providers.dart';
import 'package:first_sentence_mobile/core/diagnostics/performance_tracker.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_library_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/learning_content_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_ai/application/audio_pipeline.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_chat_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_ai_file_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/local_session_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/voice_asset_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/data/conversation_role_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_provider.dart';

import '../../../../test/support/local_ai_fakes.dart';

final DateTime _now = DateTime.utc(2026, 11, 9, 8);

final class _NoopGateway implements DeviceFileGateway {
  @override
  Future<PickedDeviceFile?> pickJsonFile() async => null;

  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

final class _NoopContentGateway implements LearningContentFileGateway {
  @override
  Future<PickedDeviceFile?> pickLearningContentFile() async => null;
}

final class _FakeContentTransfer extends LearningTransferService {
  _FakeContentTransfer(this.file)
    : super(
        gateway: _NoopGateway(),
        contentGateway: _NoopContentGateway(),
        currentDatabaseSchemaVersion: 17,
      );

  final LearningContentFile file;

  @override
  Future<PickedLearningContent?> pickContent() async => PickedLearningContent(
    file: file,
    source: PickedDeviceFile(fileName: 'content.json', bytes: Uint8List(0)),
  );
}

List<LearningQuestion> _questions(String wordId) {
  return [
    LearningQuestion(
      id: '$wordId.general',
      type: LearningQuestionType.choice,
      stem: 'Choose the meaning of $wordId.',
      options: const ['definition', 'other'],
      answers: const ['definition'],
    ),
    LearningQuestion(
      id: '$wordId.choice',
      type: LearningQuestionType.choice,
      stem: 'Choose the form of $wordId.',
      options: const ['trace', 'other'],
      answers: const ['trace'],
      formKey: 'base',
    ),
    LearningQuestion(
      id: '$wordId.fill',
      type: LearningQuestionType.fillBlank,
      stem: 'Write the base form: ___',
      answers: const ['trace'],
      formKey: 'base',
    ),
  ];
}

LearningPack _pack() {
  return LearningPack(
    id: 'trace.pack',
    version: 1,
    title: 'Trace pack',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [
      LearningWord(
        id: 'trace.word',
        headword: 'trace',
        senseKey: 'definition',
        definitions: const ['follow'],
        forms: const [LearningForm(key: 'base', text: 'trace')],
        questions: _questions('trace.word'),
      ),
    ],
  );
}

Future<List<String>> _traceNames(ProviderContainer container) async {
  final events = await container.read(appDiagnosticsProvider).events();
  return [
    for (final event in events)
      if (event.eventType == 'performance')
        event.context['traceName']! as String,
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AppDiagnostics diagnostics;
  late PerformanceTracker tracker;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    diagnostics = AppDiagnostics(store: MemoryDiagnosticLogStore());
    tracker = PerformanceTracker(diagnostics);
    final library = LearningLibraryRepository(
      db,
      clock: FixedLearningClock(_now),
    );
    final preview = await library.previewContentImport(
      LearningContentFile(packs: [_pack()]),
    );
    await library.applyContentImport(ContentImportPlan.fromPreview(preview));
    await library.savePlan(
      materialIds: const ['trace.pack'],
      languageCode: 'en',
      dailyNewCount: 1,
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('home load and session start create the named traces', () async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
        appDiagnosticsProvider.overrideWithValue(diagnostics),
        performanceTrackerProvider.overrideWithValue(tracker),
      ],
    );
    addTearDown(container.dispose);

    final home = await container.read(learningHomeReadyProvider.future);
    expect(home, isNotNull);
    expect(home!.today, isA<StudyDay>());

    await container.read(learningSessionProvider.notifier).start();
    expect(
      container.read(learningSessionProvider).phase,
      isNot(LearningSessionPhase.idle),
    );

    final names = await _traceNames(container);
    expect(names, containsAll(['learningHomeLoad', 'learningSessionStart']));
    final homeTrace = tracker.recentTraces('learningHomeLoad').single;
    expect(homeTrace.cancelled, isFalse);
    expect(homeTrace.context['wordCountBucket'], '1-99');
    final sessionTrace = tracker.recentTraces('learningSessionStart').single;
    expect(sessionTrace.cancelled, isFalse);
  });

  test('a failed home load cancels its trace', () async {
    await db.close();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appDiagnosticsProvider.overrideWithValue(diagnostics),
        performanceTrackerProvider.overrideWithValue(tracker),
      ],
    );
    addTearDown(container.dispose);

    await expectLater(
      container.read(learningHomeReadyProvider.future),
      throwsA(anything),
    );
    final trace = tracker.recentTraces('learningHomeLoad').single;
    expect(trace.cancelled, isTrue);
  });

  test('content import is a bounded trace', () async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
        appDiagnosticsProvider.overrideWithValue(diagnostics),
        performanceTrackerProvider.overrideWithValue(tracker),
        learningTransferServiceProvider.overrideWithValue(
          _FakeContentTransfer(LearningContentFile(packs: [_pack()])),
        ),
      ],
    );
    addTearDown(container.dispose);

    final controller = container.read(contentImportProvider.notifier);
    await controller.pickAndPreview();
    expect(container.read(contentImportProvider).canImport, isTrue);
    await controller.confirmImport();

    final names = await _traceNames(container);
    expect(names, contains('contentImport'));
    final trace = tracker.recentTraces('contentImport').single;
    expect(trace.cancelled, isFalse);
    expect(trace.context['wordCountBucket'], '1-99');
    expect(trace.context['fileSizeBucket'], isNull);
    expect(
      container.read(contentImportProvider).phase,
      ContentImportPhase.success,
    );
  });

  test('chat load and send create the named traces', () async {
    final files = LocalAiFileStore.forAppSupport();
    final roles = ConversationRoleRepository(db);
    final assets = VoiceAssetRepository(db, files);
    final sessions = LocalSessionRepository(db, files, assets);
    final role = await roles.ensureDefaultRole(SpaceId.guest());
    final resolution = await roles.resolveRole(SpaceId.guest(), role.id);
    final session = await sessions.createSession(
      space: SpaceId.guest(),
      mode: LocalChatMode.general,
      ttsContext: const TtsExecutionContext.mimo(),
      role: resolution!,
      autoPlay: true,
    );
    final llm = ControllableLlmClient();
    final output = RecordingAudioOutput();
    final controller = LocalChatController(
      space: SpaceId.guest(),
      sessionId: session.id,
      sessions: sessions,
      llm: llm,
      audioService: SegmentAudioService(
        space: SpaceId.guest(),
        tts: FakeTtsSynthesizer(const []),
        assets: assets,
        files: files,
        voiceKeys: MimoKeyStore(MemorySecureValueStore()),
        delay: (_) async {},
      ),
      files: files,
      incrementalPlayback: IncrementalPlaybackQueue(output),
      playbackQueue: AudioPlaybackQueue(output),
      onTrace: (name, context) => tracker.startTrace(name, context: context),
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.state.session, isNotNull);

    final send = controller.send('hello');
    await _waitUntil(() => llm.hasPendingReply);
    llm.complete('hi');
    await send;

    final names = [
      for (final trace in tracker.recentTraces('chatLoad')) trace.name,
      for (final trace in tracker.recentTraces('chatSend')) trace.name,
    ];
    expect(names, containsAll(['chatLoad', 'chatSend']));
    expect(tracker.recentTraces('chatLoad').single.cancelled, isFalse);
    expect(tracker.recentTraces('chatSend').single.cancelled, isFalse);
  });
}

Future<void> _waitUntil(bool Function() predicate) async {
  for (var index = 0; index < 1000; index++) {
    if (predicate()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  throw StateError('condition was not reached');
}
