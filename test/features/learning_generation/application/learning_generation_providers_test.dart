import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';

import '../../../support/learning_generation_background_fakes.dart';
import '../../../support/learning_generation_fakes.dart';

void main() {
  test('production persistence preflight fails before content apply', () async {
    final harness = _ProviderHarness(prepareResult: false);

    await harness.controller.start(_materialFile());
    await harness.controller.confirmImport();

    expect(harness.taskController.prepareCalls, 1);
    expect(harness.taskController.completeCalls, 0);
    expect(harness.library.previewCalls, 1);
    expect(harness.library.applyCalls, 0);
    // The failed preflight keeps the ready draft importable.
    expect(harness.controller.state.phase, LearningGenerationPhase.ready);
    expect(
      harness.controller.state.failure,
      LearningGenerationFailureKind.unknown,
    );
    expect(
      harness.taskController.state.failure?.kind,
      LearningGenerationFailureKind.unknown,
    );
    harness.dispose();
  });

  test('cleanup runs only when the user leaves the success screen', () async {
    final harness = _ProviderHarness(
      prepareResult: true,
      completeResult: false,
    );

    await harness.controller.start(_materialFile());
    await harness.controller.confirmImport();

    // Success keeps the task data until the explicit leave.
    expect(harness.taskController.prepareCalls, 1);
    expect(harness.taskController.completeCalls, 0);
    expect(harness.library.applyCalls, 1);
    expect(harness.controller.state.phase, LearningGenerationPhase.success);
    expect(harness.controller.state.failure, isNull);

    await harness.controller.leaveSuccess();

    expect(harness.taskController.completeCalls, 1);
    expect(harness.controller.state.phase, LearningGenerationPhase.idle);
    harness.dispose();
  });
}

PickedDeviceFile _materialFile() => PickedDeviceFile(
  fileName: 'notes.txt',
  bytes: Uint8List.fromList(utf8.encode('She commutes by train.')),
);

class _ProviderHarness {
  _ProviderHarness({required bool prepareResult, bool completeResult = true}) {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    library = FakeLearningLibraryRepository(db);
    final service = LearningGenerationService(
      reader: FakeLearningMaterialReader(
        extracted: fakeExtractedMaterial('She commutes by train.'),
      ),
      chunker: const LearningMaterialChunker(),
      generator: FakeLearningMaterialGenerator(),
      merger: GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: FixedLearningClock(DateTime.utc(2026, 11, 2)),
    );
    taskController =
        FakeLearningGenerationTaskController(
            initialSnapshot: fakeTaskSnapshot(
              phase: LearningGenerationTaskPhase.importing,
            ),
          )
          ..pendingImportPersistence = true
          ..prepareResult = prepareResult
          ..completeResult = completeResult;
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        libraryRepositoryProvider.overrideWithValue(library),
        learningGenerationServiceProvider.overrideWithValue(service),
        learningGenerationTaskStoreProvider.overrideWithValue(
          FakeLearningGenerationTaskStore(),
        ),
        learningGenerationTaskControllerProvider.overrideWith(
          (ref) => taskController,
        ),
      ],
    );
    controller = container.read(learningGenerationControllerProvider.notifier);
  }

  late final AppDatabase db;
  late final FakeLearningLibraryRepository library;
  late final FakeLearningGenerationTaskController taskController;
  late final ProviderContainer container;
  late final LearningGenerationController controller;

  void dispose() {
    container.dispose();
    db.close();
  }
}
