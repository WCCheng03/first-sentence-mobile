import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway_provider.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_backup_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/learning_session_controller.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_backup_service.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/backup_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/canonical_words.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/content_codec.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/merge_planner.dart';

final DateTime _now = DateTime.utc(2026, 10, 22, 8);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'confirm restore keeps an empty v3 backup empty and notifies once',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final library = LearningLibraryRepository(
        db,
        clock: FixedLearningClock(_now),
      );
      var changes = 0;
      final controller = _SeededBackupController(
        backupService: LearningBackupService(
          database: db,
          gateway: _NoopDeviceFileGateway(),
          clock: FixedLearningClock(_now),
        ),
        onLibraryChanged: () => changes++,
        initial: BackupRestoreState(
          phase: BackupRestorePhase.awaitingMode,
          backup: _emptyBackup(),
          mode: RestoreMode.replaceAll,
        ),
      );
      addTearDown(controller.dispose);

      await controller.confirmRestore();

      expect(controller.state.phase, BackupRestorePhase.success);
      expect(await library.currentPlan(), isNull);
      expect(await library.listPacks(), isEmpty);
      expect(await db.select(db.learningCards).get(), isEmpty);
      expect(changes, 1);
    },
  );

  test('confirm restore applies the backup single plan', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final library = LearningLibraryRepository(
      db,
      clock: FixedLearningClock(_now),
    );
    final backup = _onePlanBackup();
    var changes = 0;
    final controller = _SeededBackupController(
      backupService: LearningBackupService(
        database: db,
        gateway: _NoopDeviceFileGateway(),
        clock: FixedLearningClock(_now),
      ),
      onLibraryChanged: () => changes++,
      initial: BackupRestoreState(
        phase: BackupRestorePhase.awaitingMode,
        backup: backup,
        mode: RestoreMode.mergeUseBackup,
      ),
    );
    addTearDown(controller.dispose);

    await controller.confirmRestore();

    expect(controller.state.phase, BackupRestorePhase.success);
    final plan = (await library.currentPlan())!;
    expect(plan.id, backup.plan!.id);
    expect(plan.materialIds, backup.plan!.materialIds);
    expect((await library.listPacks()).single.id, backup.sources.single.id);
    expect(await db.select(db.learningCards).get(), hasLength(1));
    expect(changes, 1);
  });

  test(
    'same-container restore restarts a live session from persisted state',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final gateway = _NoopDeviceFileGateway();
      final clock = FixedLearningClock(_now);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          learningClockProvider.overrideWithValue(clock),
          deviceFileGatewayProvider.overrideWithValue(gateway),
        ],
      );
      addTearDown(container.dispose);

      final seeded = _onePlanBackup();
      final library = container.read(libraryRepositoryProvider);
      await library.applyContentImport(
        ContentImportPlan.unchecked(
          LearningContentFile(packs: [seeded.sources.single]),
        ),
      );
      final plan = await library.savePlan(
        materialIds: const ['backup.source'],
        languageCode: 'en',
        dailyNewCount: seeded.plan!.dailyNewCount,
      );
      await container
          .read(studyRepositoryProvider)
          .loadOrCreateDay(plan: plan, clock: clock);
      final bytes = await container
          .read(learningBackupServiceProvider)
          .exportBackup(now: _now);
      gateway.pickJsonResult = PickedDeviceFile(
        fileName: 'learning-backup.json',
        bytes: bytes,
      );

      final oldController = container.read(learningSessionProvider.notifier);
      await oldController.start();
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.showingWord,
      );
      await oldController.remember();
      expect(
        container.read(learningSessionProvider).phase,
        LearningSessionPhase.answering,
      );

      final restore = container.read(backupRestoreProvider.notifier);
      await restore.pickBackup();
      restore.selectMode(RestoreMode.replaceAll);
      await restore.confirmRestore();
      expect(
        container.read(backupRestoreProvider).phase,
        BackupRestorePhase.success,
      );

      final resumedController = container.read(
        learningSessionProvider.notifier,
      );
      expect(identical(resumedController, oldController), isTrue);
      await resumedController.ensureCurrentContext();

      final resumed = container.read(learningSessionProvider);
      expect(resumed.today!.planId, plan.id);
      expect(resumed.today!.localDate, clock.localDate(_now));
      expect(resumed.phase, LearningSessionPhase.showingWord);
      expect(resumed.currentItem!.item.learningStage, LearningWordStage.card);
    },
  );
}

LearningBackup _emptyBackup() => LearningBackup(
  createdAt: _now,
  appVersion: '1.0.0-test',
  sources: const [],
  canonicalWords: const [],
  plan: null,
  reviewEvents: const [],
  attempts: const [],
  dailyItems: const [],
  questionProgress: const [],
);

LearningBackup _onePlanBackup() {
  final pack = _hashPack(
    LearningPack(
      id: 'backup.source',
      version: 1,
      title: 'Backup source',
      language: const LearningLanguage(code: 'en', name: 'English'),
      words: const [
        LearningWord(
          id: 'backup.word',
          headword: 'travel',
          senseKey: 'journey',
          forms: [LearningForm(key: 'base', text: 'travel')],
          definitions: ['旅行'],
          questions: [
            LearningQuestion(
              id: 'backup.word.general',
              type: LearningQuestionType.dictation,
              stem: 'Spell the word travel.',
              answers: ['travel'],
            ),
            LearningQuestion(
              id: 'backup.word.base',
              type: LearningQuestionType.fillBlank,
              stem: 'Write the base form: ___',
              formKey: 'base',
              answers: ['travel'],
            ),
            LearningQuestion(
              id: 'backup.word.base.two',
              type: LearningQuestionType.dictation,
              stem: 'Spell the base form: ___',
              formKey: 'base',
              answers: ['travel'],
            ),
          ],
        ),
      ],
    ),
  );
  final canonical = buildCanonicalWords([
    SourceWord(
      packId: pack.id,
      languageCode: pack.language.code,
      word: pack.words.single,
    ),
  ]).single;
  final plan = LearningPlan(
    id: 'backup.plan',
    languageCode: 'en',
    materialIds: const ['backup.source'],
    dailyNewCount: 6,
    createdAt: _now,
    updatedAt: _now,
  );
  return LearningBackup(
    createdAt: _now,
    appVersion: '1.0.0-test',
    sources: [pack],
    canonicalWords: [canonical],
    plan: plan,
    reviewEvents: const [],
    attempts: const [],
    dailyItems: const [],
    questionProgress: const [],
  );
}

LearningPack _hashPack(LearningPack pack) {
  return LearningPack(
    id: pack.id,
    version: pack.version,
    title: pack.title,
    description: pack.description,
    language: pack.language,
    words: pack.words,
    source: pack.source,
    contentHash: computeContentHash(pack),
  );
}

final class _SeededBackupController extends BackupRestoreController {
  _SeededBackupController({
    required super.backupService,
    required BackupRestoreState initial,
    super.onLibraryChanged,
  }) : super(clock: FixedLearningClock(_now)) {
    state = initial;
  }
}

final class _NoopDeviceFileGateway implements DeviceFileGateway {
  PickedDeviceFile? pickJsonResult;

  @override
  Future<PickedDeviceFile?> pickAudioFile() async => null;

  @override
  Future<PickedDeviceFile?> pickJsonFile() async => pickJsonResult;

  @override
  Future<void> shareFile({
    required String fileName,
    required Uint8List bytes,
  }) async {}
}
