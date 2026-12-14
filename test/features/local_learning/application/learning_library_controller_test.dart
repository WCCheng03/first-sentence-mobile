import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/learning_content_file_gateway.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_library_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_external_store.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';

import 'dart:io';

import '../../../support/learning_content_sqlite_fixtures.dart';

import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

final DateTime _now = DateTime.utc(2026, 10, 23, 8);

LearningPack _pack({
  String id = 'source.business',
  String title = 'Business',
  int version = 1,
  List<LearningWord>? words,
  LearningLanguage language = const LearningLanguage(
    code: 'en',
    name: 'English',
  ),
}) {
  return LearningPack(
    id: id,
    version: version,
    title: title,
    language: language,
    words: words ?? [_word(id: 'meeting', headword: 'meeting')],
  );
}

/// A v3 word: one playable general question plus two base-form questions.
LearningWord _word({
  required String id,
  required String headword,
  List<LearningQuestion>? questions,
}) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: 'meeting-event',
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: const ['会议'],
    questions: questions ?? _questions(id, headword),
  );
}

List<LearningQuestion> _questions(String id, String headword) {
  final answers = [headword];
  return [
    LearningQuestion(
      id: '$id.general',
      type: LearningQuestionType.dictation,
      stem: 'Spell $headword.',
      answers: answers,
    ),
    LearningQuestion(
      id: '$id.base.fill',
      type: LearningQuestionType.fillBlank,
      stem: 'Write the base form: ___',
      formKey: 'base',
      answers: answers,
    ),
    LearningQuestion(
      id: '$id.base.spell',
      type: LearningQuestionType.dictation,
      stem: 'Spell the base form: ___',
      formKey: 'base',
      answers: answers,
    ),
  ];
}

String _content(LearningPack pack) {
  return encodeLearningContent(LearningContentFile(packs: [pack]));
}

String _invalidContent() {
  return jsonEncode({
    'format': LearningContentFile.formatValue,
    'schemaVersion': 1,
    'exportedAt': _now.toIso8601String(),
    'packs': <Object>[],
  });
}

PickedDeviceFile _picked(String name, String source) => PickedDeviceFile(
  fileName: name,
  bytes: Uint8List.fromList(utf8.encode(source)),
);

Future<ProviderContainer> _container({
  required AppDatabase db,
  required DeviceFileGateway gateway,
}) async {
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
      deviceFileGatewayProvider.overrideWithValue(gateway),
      learningContentFileGatewayProvider.overrideWithValue(
        gateway as LearningContentFileGateway,
      ),
      learningBootstrapProvider.overrideWith((ref) async {}),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  late AppDatabase db;
  late _FakeDeviceFileGateway gateway;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    gateway = _FakeDeviceFileGateway();
  });

  tearDown(() => db.close());

  test('provider constructs a repository over the canonical schema', () async {
    final container = await _container(db: db, gateway: gateway);
    final repo = container.read(libraryRepositoryProvider);

    await repo.applyContentImport(
      ContentImportPlan.unchecked(LearningContentFile(packs: [_pack()])),
    );
    final plan = await repo.savePlan(
      materialIds: const ['source.business'],
      languageCode: 'en',
      dailyNewCount: 10,
    );

    expect((await repo.currentPlan())!.id, plan.id);
    expect(await repo.matchingWords(plan), hasLength(1));
  });

  test('sqlite import writes words directly into the database', () async {
    final bytes = await buildLearningContentSqlite(
      packs: [_pack(id: 'ext.via.controller')],
    );
    gateway.pickResult = PickedDeviceFile(fileName: 'ext.db', bytes: bytes);
    final externalDir = Directory.systemTemp.createTempSync(
      'langrage-controller-external-',
    );
    addTearDown(() => externalDir.deleteSync(recursive: true));
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
        deviceFileGatewayProvider.overrideWithValue(gateway),
        learningContentFileGatewayProvider.overrideWithValue(
          gateway as LearningContentFileGateway,
        ),
        libraryRepositoryProvider.overrideWithValue(
          LearningLibraryRepository(
            db,
            clock: FixedLearningClock(_now),
            externalStore: LearningLibraryExternalStore(
              db,
              directoryResolver: () async => externalDir,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(contentImportProvider.notifier);

    await controller.pickAndPreview();
    expect(container.read(contentImportProvider).preview, isNotNull);
    await controller.confirmImport();

    final packs = await db.select(db.learningPacks).get();
    expect(packs.single.storageKind, isNull);
    expect(packs.single.relativePath, isNull);
    expect(await db.select(db.sourceWords).get(), hasLength(1));
    expect(externalDir.listSync().whereType<File>(), isEmpty);
  });

  test('valid preview can be committed and reports success', () async {
    final content = _content(_pack());
    gateway.pickResult = _picked('content.json', content);
    final container = await _container(db: db, gateway: gateway);
    final controller = container.read(contentImportProvider.notifier);

    await controller.pickAndPreview();
    expect(container.read(contentImportProvider).preview, isNotNull);
    expect(container.read(contentImportProvider).conflicts, isEmpty);

    await controller.confirmImport();

    final importState = container.read(contentImportProvider);
    expect(importState.success, isTrue, reason: importState.errorMessage);
    final materials = await container.read(
      learningResourceMaterialsProvider.future,
    );
    expect(materials.single.id, 'source.business');
  });

  test('content import refreshes and restarts a live session', () async {
    final container = await _container(db: db, gateway: gateway);
    final repo = container.read(libraryRepositoryProvider);
    await repo.applyContentImport(
      ContentImportPlan.unchecked(LearningContentFile(packs: [_pack()])),
    );
    final plan = await repo.savePlan(
      materialIds: const ['source.business'],
      languageCode: 'en',
      dailyNewCount: 10,
    );
    final oldController = container.read(learningSessionProvider.notifier);
    await oldController.start();
    expect(
      container.read(learningSessionProvider).phase,
      LearningSessionPhase.showingWord,
    );
    await oldController.remember();

    gateway.pickResult = _picked(
      'content.json',
      _content(
        _pack(
          id: 'source.extra',
          title: 'Extra',
          words: [_word(id: 'travel', headword: 'travel')],
        ),
      ),
    );
    final import = container.read(contentImportProvider.notifier);
    await import.pickAndPreview();
    expect(container.read(contentImportProvider).conflicts, isEmpty);
    await import.confirmImport();
    final changedImport = container.read(contentImportProvider);
    expect(
      changedImport.success,
      isTrue,
      reason:
          '${changedImport.phase} decisions=${changedImport.decisions} '
          'error=${changedImport.errorMessage}',
    );
    expect(await repo.loadPack('source.extra'), isNotNull);

    final resumedController = container.read(learningSessionProvider.notifier);
    expect(identical(resumedController, oldController), isTrue);
    await resumedController.ensureCurrentContext();

    final resumed = container.read(learningSessionProvider);
    expect(resumed.today!.planId, plan.id);
    expect(resumed.today!.localDate, '2026-10-23');
    final persisted = (await db.select(db.dailyItems).get()).single;
    expect(
      resumed.currentItem!.item.learningStage.wire,
      persisted.learningStage,
    );
  });

  test('selected import language overrides every pack language', () async {
    gateway.pickResult = _picked('content.json', _content(_pack()));
    final container = await _container(db: db, gateway: gateway);
    final repo = container.read(libraryRepositoryProvider);
    final controller = container.read(contentImportProvider.notifier);
    const language = LearningLanguage(
      code: 'ja',
      name: '日语',
      nativeName: '日本語',
    );

    await controller.pickAndPreview(language: language);

    final preview = container.read(contentImportProvider).preview;
    expect(preview, isNotNull);
    expect(preview!.packs.single.language.code, 'ja');
    expect(preview.packs.single.language.name, '日语');

    await controller.confirmImport();

    final imported = await repo.loadPack('source.business');
    expect(imported, isNotNull);
    expect(imported!.language.code, 'ja');
    expect(imported.language.nativeName, '日本語');
  });

  test('invalid content is exposed without mutating the library', () async {
    gateway.pickResult = _picked('invalid.json', _invalidContent());
    final container = await _container(db: db, gateway: gateway);
    final controller = container.read(contentImportProvider.notifier);

    await controller.pickAndPreview();

    final state = container.read(contentImportProvider);
    expect(state.errors.map((entry) => entry.path), contains('schemaVersion'));
    expect(state.error, isNotNull);
    expect(state.success, isFalse);
    expect(
      await container.read(libraryRepositoryProvider).listPacks(),
      isEmpty,
    );
  });

  test(
    'equal-hash source is a ready no-op with no conflict decision',
    () async {
      final pack = _pack();
      gateway.pickResult = _picked('content.json', _content(pack));
      final container = await _container(db: db, gateway: gateway);
      final repo = container.read(libraryRepositoryProvider);
      await repo.applyContentImport(
        ContentImportPlan.fromPreview(
          await repo.previewContentImport(LearningContentFile(packs: [pack])),
        ),
      );
      final controller = container.read(contentImportProvider.notifier);

      await controller.pickAndPreview();

      expect(
        container.read(contentImportProvider).phase,
        ContentImportPhase.ready,
      );
      expect(container.read(contentImportProvider).conflicts, isEmpty);
      await controller.confirmImport();
      final state = container.read(contentImportProvider);
      expect(state.success, isTrue);
      expect(state.importResult?.appliedCount, 0);
      expect(state.importResult?.noOpCount, 1);
      expect(state.importResult?.skippedCount, 0);
      expect((await repo.listPacks()).single.title, 'Business');
    },
  );

  test(
    'a changed source requires an explicit decision before import',
    () async {
      final container = await _container(db: db, gateway: gateway);
      final repo = container.read(libraryRepositoryProvider);
      await repo.applyContentImport(
        ContentImportPlan.fromPreview(
          await repo.previewContentImport(
            LearningContentFile(packs: [_pack(title: 'Original')]),
          ),
        ),
      );
      gateway.pickResult = _picked(
        'content.json',
        _content(_pack(title: 'Changed')),
      );
      final controller = container.read(contentImportProvider.notifier);

      await controller.pickAndPreview();
      expect(
        container.read(contentImportProvider).phase,
        ContentImportPhase.awaitingConflicts,
      );

      await controller.confirmImport();
      expect(container.read(contentImportProvider).hasError, isTrue);
      expect((await repo.loadPack('source.business'))!.title, 'Original');

      controller.chooseConflict('source.business', PackConflictChoice.skip);
      await controller.confirmImport();

      final skippedState = container.read(contentImportProvider);
      expect(skippedState.success, isTrue);
      expect(skippedState.importResult?.appliedCount, 0);
      expect(skippedState.importResult?.noOpCount, 0);
      expect(skippedState.importResult?.skippedCount, 1);
      expect((await repo.loadPack('source.business'))!.title, 'Original');
    },
  );

  test('content import updates structured chat option providers', () async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
        deviceFileGatewayProvider.overrideWithValue(gateway),
        learningContentFileGatewayProvider.overrideWithValue(gateway),
        // Skip the bundled-asset bootstrap so only imported content counts.
        learningBootstrapProvider.overrideWith((ref) async {}),
      ],
    );
    addTearDown(container.dispose);
    final repo = container.read(libraryRepositoryProvider);

    await repo.applyContentImport(
      ContentImportPlan.fromPreview(
        await repo.previewContentImport(LearningContentFile(packs: [_pack()])),
      ),
    );

    // Keep the providers alive like an open AI form with cached options.
    container.listen(learningStructuredChatLanguagesProvider, (_, __) {});

    expect(
      (await container.read(learningStructuredChatLanguagesProvider.future))
          .map((language) => language.code),
      ['en'],
    );

    // Import a Japanese pack through the import controller.
    gateway.pickResult = _picked(
      'content.json',
      _content(
        _pack(
          id: 'source.daily',
          title: 'Daily',
          language: const LearningLanguage(code: 'ja', name: '日语'),
          words: [_word(id: 'greeting', headword: 'greeting')],
        ),
      ),
    );
    final controller = container.read(contentImportProvider.notifier);
    await controller.pickAndPreview();
    await controller.confirmImport();
    expect(container.read(contentImportProvider).success, isTrue);

    await pumpEventQueue();
    final languages = container
        .read(learningStructuredChatLanguagesProvider)
        .requireValue;
    expect(
      languages.map((language) => language.code),
      containsAll(['en', 'ja']),
    );
  });

  test(
    'content import ignores a second pick while the picker is busy',
    () async {
      final blocking = _BlockingDeviceFileGateway();
      final container = await _container(db: db, gateway: blocking);
      final controller = container.read(contentImportProvider.notifier);

      final first = controller.pickAndPreview();
      expect(container.read(contentImportProvider).loading, isTrue);
      final second = controller.pickAndPreview();
      expect(blocking.pickJsonCalls, 1);

      blocking.pickGate.complete(null);
      await Future.wait([first, second]);
      expect(blocking.pickJsonCalls, 1);
      expect(container.read(contentImportProvider).idle, isTrue);
    },
  );

  test('saving a plan prepares the current day once', () async {
    final studySpy = _CountingStudyRepository(db);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        learningClockProvider.overrideWithValue(FixedLearningClock(_now)),
        deviceFileGatewayProvider.overrideWithValue(gateway),
        learningContentFileGatewayProvider.overrideWithValue(gateway),
        studyRepositoryProvider.overrideWithValue(studySpy),
        learningBootstrapProvider.overrideWith((ref) async {}),
      ],
    );
    addTearDown(container.dispose);

    final repo = container.read(libraryRepositoryProvider);
    await repo.applyContentImport(
      ContentImportPlan.unchecked(LearningContentFile(packs: [_pack()])),
    );

    final planEvents = <LearningPlan?>[];
    container.listen(learningCurrentPlanProvider, (_, next) {
      if (next.hasValue) {
        planEvents.add(next.value);
      }
    }, fireImmediately: true);
    container.listen(learningPlanEditorProvider(null), (_, __) {});

    final controller = container.read(
      learningPlanEditorProvider(null).notifier,
    );
    controller.selectLanguage('en');
    controller.toggleMaterial('source.business');
    final saved = await controller.save(dailyNewCount: 10);

    expect(saved, isNotNull);
    expect(studySpy.prepareCalls, 1);
    final streamed = await _waitForCurrentPlan(container, saved!.id);
    expect(streamed, isNotNull);
    expect(streamed!.materialIds, ['source.business']);
    expect(planEvents.map((plan) => plan?.id), contains(saved.id));
  });
}

class _FakeDeviceFileGateway
    implements DeviceFileGateway, LearningContentFileGateway {
  PickedDeviceFile? pickResult;
  int pickJsonCalls = 0;

  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<PickedDeviceFile?> pickJsonFile() async {
    pickJsonCalls++;
    return pickResult;
  }

  @override
  Future<PickedDeviceFile?> pickLearningContentFile() async {
    pickJsonCalls++;
    return pickResult;
  }

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

final class _BlockingDeviceFileGateway
    implements DeviceFileGateway, LearningContentFileGateway {
  final Completer<PickedDeviceFile?> pickGate = Completer<PickedDeviceFile?>();
  int pickJsonCalls = 0;

  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<PickedDeviceFile?> pickJsonFile() {
    pickJsonCalls++;
    return pickGate.future;
  }

  @override
  Future<PickedDeviceFile?> pickLearningContentFile() {
    pickJsonCalls++;
    return pickGate.future;
  }

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}

class _CountingStudyRepository extends StudyRepository {
  // ignore: use_super_parameters
  _CountingStudyRepository(AppDatabase database)
    : super(database, clock: FixedLearningClock(_now));

  int prepareCalls = 0;

  @override
  Future<StudyDay> loadOrCreateDay({
    required LearningPlan plan,
    required LearningClock clock,
  }) async {
    prepareCalls++;
    return super.loadOrCreateDay(plan: plan, clock: clock);
  }
}

Future<LearningPlan?> _waitForCurrentPlan(
  ProviderContainer container,
  String planId,
) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    final value = container.read(learningCurrentPlanProvider).valueOrNull;
    if (value?.id == planId) {
      return value;
    }
    await pumpEventQueue(times: 1);
  }
  return null;
}
