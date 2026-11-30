import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/diagnostics/performance_tracker.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/word_re_review_service.dart';
import 'package:first_sentence_mobile/features/local_learning/application/local_learning_providers.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/learning_generation_task_controller.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_generation_service.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_reader.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_merger.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_import_summary.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/data/study_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/study_schedule.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_clock.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

import '../../../support/learning_generation_background_fakes.dart';
import '../../../support/learning_generation_fakes.dart';

/// 35 characters without sentence punctuation: exactly two 20/15 chunks.
const String twoChunkText = 'She commutes by train every morning';

PickedDeviceFile materialFile() => PickedDeviceFile(
  fileName: 'notes.txt',
  bytes: Uint8List.fromList(utf8.encode(twoChunkText)),
);

LearningQuestion generalQuestion(int wordIndex) => LearningQuestion(
  id: 'q.$wordIndex.extra',
  type: LearningQuestionType.choice,
  stem: '“extra”在这里最接近哪个意思？',
  options: const ['通勤', '不相关', '错误', '另一个意思'],
  answers: const ['通勤'],
  explanation: '测试补充的一般释义题。',
);

void main() {
  late AppDatabase db;
  late FakeLearningLibraryRepository library;
  late _ManualReReviewGenerator generator;
  late LearningGenerationController controller;

  setUp(() {
    db = RollbackTestDatabase.forTesting(NativeDatabase.memory());
    library = FakeLearningLibraryRepository(db);
  });

  tearDown(() {
    controller.dispose();
    db.close();
  });

  void buildController({
    PerformanceTraceStarter? onTrace,
    Map<int, Object> failures = const {},
    GeneratedPackMerger? merger,
    LearningGenerationTaskStore? taskStore,
    Future<void> Function()? flushDraftBeforeDiscard,
    Future<bool> Function()? prepareImportPersistence,
    Future<void> Function()? cleanupImportedTask,
    WordReReviewService? reReviewService,
  }) {
    generator = _ManualReReviewGenerator(failures: failures);
    final service = LearningGenerationService(
      reader: FakeLearningMaterialReader(
        extracted: fakeExtractedMaterial(twoChunkText),
      ),
      chunker: const LearningMaterialChunker(targetChars: 20),
      generator: generator,
      merger: merger ?? GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: FixedLearningClock(DateTime.utc(2026, 10, 27)),
    );
    controller = LearningGenerationController(
      service: service,
      library: library,
      taskStore: taskStore,
      flushDraftBeforeDiscard: flushDraftBeforeDiscard,
      prepareImportPersistence: prepareImportPersistence,
      cleanupImportedTask: cleanupImportedTask,
      reReviewService:
          reReviewService ?? WordReReviewService(generator: generator),
      onTrace: onTrace,
      onLibraryChanged: () {},
    );
  }

  test(
    'controller exposes extracting, generating, reviewing and ready',
    () async {
      buildController();
      final phases = <LearningGenerationPhase>[];
      controller.addListener((state) => phases.add(state.phase));

      await controller.start(materialFile());

      final state = controller.state;
      expect(state.phase, LearningGenerationPhase.ready);
      expect(state.draft, isNotNull);
      expect(state.validationIssues, isEmpty);
      expect(state.canImport, isTrue);
      expect(state.source, isNotNull);
      expect(
        phases,
        containsAllInOrder([
          LearningGenerationPhase.extracting,
          LearningGenerationPhase.generating,
          LearningGenerationPhase.reviewing,
          LearningGenerationPhase.ready,
        ]),
      );
    },
  );

  test('cancel stops the current request and discards the draft', () async {
    buildController();
    final future = controller.start(materialFile());
    controller.cancel();
    await future;

    expect(controller.state.phase, LearningGenerationPhase.cancelled);
    expect(controller.state.draft, isNull);
  });

  test('failed chunk retry keeps completed chunks', () async {
    buildController(
      failures: {
        1: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      },
    );
    await controller.start(materialFile());
    expect(controller.state.phase, LearningGenerationPhase.failed);
    expect(controller.state.failedChunkIndex, 1);
    expect(
      controller.state.failure,
      LearningGenerationFailureKind.schemaInvalid,
    );

    await controller.retryFailedChunk();

    expect(controller.state.phase, LearningGenerationPhase.ready);
    expect(controller.state.draft!.reviewedChunks, hasLength(2));
    expect(controller.state.failedChunkIndex, isNull);
    expect(controller.state.canImport, isTrue);
  });

  test('discard clears a failed run and its raw source context', () async {
    buildController(
      failures: {
        1: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      },
    );
    await controller.start(materialFile());
    expect(controller.state.draft, isNotNull);
    expect(controller.state.source, isNotNull);

    controller.discard();

    expect(controller.state.phase, LearningGenerationPhase.idle);
    expect(controller.state.draft, isNull);
    expect(controller.state.source, isNull);
  });

  test('a stale canceled run cannot clobber a newer run', () async {
    final first = Completer<ExtractedLearningMaterial>();
    final second = Completer<ExtractedLearningMaterial>();
    final reader = _QueueMaterialReader([first, second]);
    final service = LearningGenerationService(
      reader: reader,
      chunker: const LearningMaterialChunker(targetChars: 20),
      generator: FakeLearningMaterialGenerator(),
      merger: GeneratedPackMerger(library: library),
      uuid: SequentialUuid(),
      clock: FixedLearningClock(DateTime.utc(2026, 10, 27)),
    );
    controller = LearningGenerationController(
      service: service,
      library: library,
      onLibraryChanged: () {},
    );

    final oldRun = controller.start(materialFile());
    controller.discard();
    final newRun = controller.start(materialFile());

    second.complete(fakeExtractedMaterial(twoChunkText, fileName: 'new.txt'));
    await newRun;
    expect(controller.state.phase, LearningGenerationPhase.ready);

    first.complete(fakeExtractedMaterial(twoChunkText, fileName: 'old.txt'));
    await oldRun;

    expect(controller.state.phase, LearningGenerationPhase.ready);
    expect(controller.state.draft!.source.fileName, 'new.txt');
  });

  test('cancel after a failed run does not poison the next retry', () async {
    buildController(
      failures: {
        1: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      },
    );
    await controller.start(materialFile());
    expect(controller.state.phase, LearningGenerationPhase.failed);
    expect(controller.state.draft!.reviewedChunks, hasLength(1));

    controller.cancel();
    await controller.retryFailedChunk();

    expect(controller.state.phase, LearningGenerationPhase.ready);
    expect(controller.state.draft!.reviewedChunks, hasLength(2));
    expect(controller.state.failedChunkIndex, isNull);
    expect(controller.state.canImport, isTrue);
  });

  test('a retry that fails again keeps the failed chunk markers', () async {
    buildController(
      failures: {
        1: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
        2: LearningGenerationException(LearningGenerationFailureKind.server),
      },
    );
    await controller.start(materialFile());
    expect(controller.state.failedChunkIndex, 1);

    await controller.retryFailedChunk();

    final state = controller.state;
    expect(state.phase, LearningGenerationPhase.failed);
    expect(state.failure, LearningGenerationFailureKind.server);
    expect(state.failedChunkIndex, 1);
    expect(state.draft!.reviewedChunks, hasLength(1));
    expect(state.canImport, isFalse);
  });

  test('merge failure during retry preserves the partial draft', () async {
    buildController(
      failures: {
        1: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      },
      merger: _MergeFailsOnRetryMerger(library: library),
    );
    await controller.start(materialFile());
    expect(controller.state.phase, LearningGenerationPhase.failed);
    expect(controller.state.failedChunkIndex, 1);

    await controller.retryFailedChunk();

    final state = controller.state;
    expect(state.phase, LearningGenerationPhase.failed);
    expect(state.failure, LearningGenerationFailureKind.server);
    expect(state.failedChunkIndex, 1);
    expect(state.draft, isNotNull);
    expect(state.draft!.reviewedChunks, hasLength(1));
  });

  test('generation failure does not call the library import', () async {
    buildController(
      failures: {
        1: LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      },
    );

    await controller.start(materialFile());

    expect(controller.state.phase, LearningGenerationPhase.failed);
    expect(library.applyCalls, 0);
  });

  test('configuration failures map to noModel', () async {
    buildController(failures: {0: LlmException(LlmFailureKind.configuration)});

    await controller.start(materialFile());

    expect(controller.state.phase, LearningGenerationPhase.failed);
    expect(controller.state.failure, LearningGenerationFailureKind.noModel);
    expect(controller.state.draft, isNull);
  });

  test('same file generates a new pack id on a second run', () async {
    buildController();

    await controller.start(materialFile());
    final first = controller.state.draft!.file.packs.single.id;
    await controller.start(materialFile());
    final second = controller.state.draft!.file.packs.single.id;

    expect(first, isNot(second));
    expect(controller.state.canImport, isTrue);
  });

  test('manual edits update the draft and never call the llm', () async {
    buildController();
    await controller.start(materialFile());
    final originalWord = controller.state.draft!.file.packs.single.words[0];

    controller.updatePackMetadata(title: '通勤英语', description: '手改后的描述');
    controller.deleteQuestion(0, 0);
    expect(controller.state.validationIssues, isNotEmpty);
    expect(controller.state.canImport, isFalse);

    controller.addQuestion(0, generalQuestion(0));
    expect(controller.state.validationIssues, isEmpty);
    expect(controller.state.canImport, isTrue);

    final updatedWord = LearningWord(
      id: originalWord.id,
      headword: 'commute',
      definitions: const ['通勤；每天往返'],
      senseKey: originalWord.senseKey,
      forms: originalWord.forms,
      questions: originalWord.questions,
    );
    controller.updateWord(0, updatedWord);
    expect(controller.state.draft!.file.packs.single.words[0].definitions, [
      '通勤；每天往返',
    ]);

    controller.deleteWord(1);
    expect(controller.state.draft!.file.packs.single.words, hasLength(1));

    controller.updateQuestion(0, 0, originalWord.questions[0]);
    expect(
      controller.state.draft!.file.packs.single.words[0].questions,
      hasLength(originalWord.questions.length),
    );

    controller.deleteQuestion(0, 0);
    expect(controller.state.validationIssues, isNotEmpty);

    expect(generator.generateCalls, 2); // one start = two chunk generations
    expect(generator.reviewCalls, 0);
  });

  test('validateDraft clears issues after the draft is valid again', () async {
    buildController();
    await controller.start(materialFile());
    controller.deleteQuestion(0, 0);
    expect(controller.validateDraft(), isNotEmpty);

    controller.addQuestion(0, generalQuestion(0));

    expect(controller.validateDraft(), isEmpty);
    expect(controller.state.canImport, isTrue);
  });

  test('sourceExcerptForWord returns the owning chunk text', () async {
    buildController();
    await controller.start(materialFile());

    final word = controller.state.draft!.file.packs.single.words.first;
    final excerpt = controller.sourceExcerptForWord(word.id);

    expect(excerpt, isNotNull);
    expect(
      controller.state.draft!.chunks
          .map((chunk) => chunk.text)
          .contains(excerpt),
      isTrue,
    );
    expect(controller.sourceExcerptForWord('w.999'), isNull);
  });

  test('addQuestion generates a uuid for a new question', () async {
    buildController();
    await controller.start(materialFile());
    final word = controller.state.draft!.file.packs.single.words[0];

    controller.addQuestion(
      0,
      LearningQuestion(
        id: '',
        wordId: word.id,
        type: LearningQuestionType.dictation,
        stem: '听写这个词。',
        answers: [word.headword],
        formKey: 'base',
      ),
    );

    final added =
        controller.state.draft!.file.packs.single.words[0].questions.last;
    expect(
      RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
          .hasMatch(added.id),
      isTrue,
    );
  });

  test(
    'reReviewWord reviews the owning chunk and updates only that word',
    () async {
      buildController();
      await controller.start(materialFile());
      final draft = controller.state.draft!;
      final word = draft.file.packs.single.words[0];
      final otherWord = draft.file.packs.single.words[1];
      final chunkIndex = draft.wordChunkIndex[word.id]!;

      generator.onInitialReview = (reviewChunk, input) {
        expect(reviewChunk.index, chunkIndex);
        expect(reviewChunk.text, controller.sourceExcerptForWord(word.id));
        expect(input.headword, word.headword);
        expect(input.definitions, word.definitions);
        return const WordReviewResult(
          verdict: WordReviewVerdict.fixable,
          findings: [
            WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
            WordReviewFinding(code: WordReviewFindingCode.questionCoverage),
          ],
        );
      };
      final draftWord = _chunkDraftFromWord(word);
      generator.correctedWord = ChunkWordDraft(
        headword: draftWord.headword,
        definitions: const ['reviewed 通勤'],
        senseKey: draftWord.senseKey,
        forms: draftWord.forms,
        questions: [
          ...draftWord.questions,
          const ChunkQuestionDraft(
            type: LearningQuestionType.choice,
            stem: '重新校对新增题',
            options: ['通勤', '不相关'],
            answers: ['通勤'],
            explanation: '重新校对补充。',
          ),
        ],
        reading: draftWord.reading,
        partOfSpeech: draftWord.partOfSpeech,
        examples: draftWord.examples,
      );

      await controller.reReviewWord(0);

      final words = controller.state.draft!.file.packs.single.words;
      expect(words, hasLength(2));
      expect(words[0].id, word.id);
      expect(words[0].definitions, ['reviewed 通勤']);
      expect(words[0].questions, hasLength(word.questions.length + 1));
      // Existing questions keep their IDs; the new one gets a uuid.
      expect(words[0].questions.first.id, word.questions.first.id);
      expect(words[0].questions.last.id, isNot(startsWith('q.')));
      expect(words[1].id, otherWord.id);
      expect(words[1].headword, otherWord.headword);
      expect(controller.state.validationIssues, isEmpty);
      expect(controller.state.canImport, isTrue);
      expect(generator.componentReviewCalls, 2);
      expect(generator.coreCalls, 1);
      expect(generator.questionCalls, 1);
      expect(generator.fullWordReviewCalls, 0);
      expect(generator.generateCalls, 2);
    },
  );

  test(
    'manual re-review updates review diff without replacing the whole draft',
    () async {
      buildController();
      await controller.start(materialFile());
      final draft = controller.state.draft!;
      final word = draft.file.packs.single.words[0];
      final otherWord = draft.file.packs.single.words[1];
      final otherDefinitions = otherWord.definitions;
      expect(controller.state.reviewChangedCount, 0);

      generator.onInitialReview = (_, __) => const WordReviewResult(
        verdict: WordReviewVerdict.fixable,
        findings: [
          WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
        ],
      );
      generator.correctedWord = _copyChunkWord(
        _chunkDraftFromWord(word),
        const ['manually corrected'],
      );

      await controller.reReviewWord(0);

      final updated = controller.state.draft!;
      expect(updated.file.packs.single.words, hasLength(2));
      expect(updated.file.packs.single.words[0].id, word.id);
      expect(updated.file.packs.single.words[1].id, otherWord.id);
      expect(updated.file.packs.single.words[1].definitions, otherDefinitions);
      expect(controller.state.reviewChangedCount, 1);
      expect(controller.state.reviewDiffs.single.wordId, word.id);
      expect(updated.reviewChangedCount, 1);
    },
  );

  test(
    'invalid re-review output keeps the draft and clears no failure',
    () async {
      buildController();
      await controller.start(materialFile());
      final draft = controller.state.draft!;

      generator.reviewError = LearningGenerationException(
        LearningGenerationFailureKind.invalidJson,
      );

      await controller.reReviewWord(0);

      expect(controller.state.draft!.file, same(draft.file));
      expect(controller.state.reviewChangedCount, 0);
      expect(controller.state.draftFailure, isNull);
      expect(controller.state.failure, isNull);
      expect(controller.state.phase, LearningGenerationPhase.ready);
    },
  );

  test(
    'verification format failure keeps the locally valid corrected word',
    () async {
      buildController();
      await controller.start(materialFile());
      final draftWord = _chunkDraftFromWord(
        controller.state.draft!.file.packs.single.words[0],
      );
      generator.onInitialReview = (_, __) => const WordReviewResult(
        verdict: WordReviewVerdict.fixable,
        findings: [
          WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
        ],
      );
      generator.correctedWord = _copyChunkWord(draftWord, const [
        'locally corrected',
      ]);
      generator.onVerificationReview = (_, __) {
        throw LearningGenerationException(
          LearningGenerationFailureKind.invalidJson,
        );
      };

      await controller.reReviewWord(0);

      final state = controller.state;
      expect(state.draft!.file.packs.single.words[0].definitions, const [
        'locally corrected',
      ]);
      expect(state.draftFailure, isNull);
      expect(state.failure, isNull);
      expect(generator.componentReviewCalls, 2);
      expect(generator.coreCalls, 1);
    },
  );

  test(
    'availability failure during correction keeps the word and reports failure',
    () async {
      buildController();
      await controller.start(materialFile());
      final before = controller.state.draft!.file.packs.single.words[0];
      generator.onInitialReview = (_, __) => const WordReviewResult(
        verdict: WordReviewVerdict.fixable,
        findings: [
          WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
        ],
      );
      generator.coreError = LearningGenerationException(
        LearningGenerationFailureKind.network,
      );

      await controller.reReviewWord(0);

      final state = controller.state;
      expect(
        state.draft!.file.packs.single.words[0].definitions,
        before.definitions,
      );
      expect(state.draftFailure, LearningGenerationFailureKind.network);
      expect(state.failure, LearningGenerationFailureKind.network);
      expect(generator.componentReviewCalls, 1);
      expect(generator.coreCalls, 1);
    },
  );

  test('reReviewWord persists manual word-review call counts', () async {
    final taskStore = FakeLearningGenerationTaskStore()
      ..snapshot = fakeTaskSnapshot(phase: LearningGenerationTaskPhase.ready);
    buildController(taskStore: taskStore);
    await controller.start(materialFile());
    generator.onReviewWord = (chunk, input) => input;
    generator.reviewFallbacks = [
      StructuredLlmCallKind.toolCallFallback,
      StructuredLlmCallKind.jsonObjectFallback,
      StructuredLlmCallKind.jsonOnlyFallback,
    ];

    await controller.reReviewWord(0);

    expect(
      taskStore.snapshot!.callCounts.countFor(
        GenerationCallCategory.manualWordReview,
      ),
      1,
    );
    expect(
      taskStore.snapshot!.callCounts.countFor(
        GenerationCallCategory.compatibilityFallback,
      ),
      3,
    );
  });

  test(
    'continued correction format failure warns while keeping a valid word',
    () async {
      buildController();
      await controller.start(materialFile());
      final before = controller.state.draft!.file.packs.single.words[0];
      generator.onInitialReview = (_, __) => const WordReviewResult(
        verdict: WordReviewVerdict.fixable,
        findings: [
          WordReviewFinding(code: WordReviewFindingCode.meaningMismatch),
        ],
      );
      generator.coreErrors = [
        LearningGenerationException(LearningGenerationFailureKind.invalidJson),
        LearningGenerationException(
          LearningGenerationFailureKind.schemaInvalid,
        ),
      ];

      await controller.reReviewWord(0);

      final state = controller.state;
      expect(state.phase, LearningGenerationPhase.ready);
      expect(
        state.draft!.file.packs.single.words[0].definitions,
        before.definitions,
      );
      expect(state.draftFailure, LearningGenerationFailureKind.schemaInvalid);
      expect(state.failure, isNull);
      expect(state.canImport, isTrue);
      expect(generator.coreCalls, 2);
    },
  );

  test('manual word-review count survives task-state persistence', () async {
    final taskStore = FakeLearningGenerationTaskStore()
      ..snapshot = fakeTaskSnapshot(phase: LearningGenerationTaskPhase.ready);
    final background = FakeLearningGenerationBackgroundService();
    final taskController = _SeedableLearningGenerationTaskController(
      store: taskStore,
      backgroundService: background,
    )..seed(taskStore.snapshot!);
    buildController(taskStore: taskStore);
    await controller.start(materialFile());
    generator.onReviewWord = (chunk, input) => input;

    await controller.reReviewWord(0);
    expect(
      taskStore.snapshot!.callCounts.countFor(
        GenerationCallCategory.manualWordReview,
      ),
      1,
    );

    await taskController.persistEditedState(controller.state);

    expect(
      taskStore.snapshot!.callCounts.countFor(
        GenerationCallCategory.manualWordReview,
      ),
      1,
    );

    await taskController.closeDraftAutosave();
    taskController.dispose();
    await background.dispose();
  });

  test('reReviewWord failure keeps the draft editable', () async {
    buildController();
    await controller.start(materialFile());
    generator.reviewError = LearningGenerationException(
      LearningGenerationFailureKind.network,
    );

    await controller.reReviewWord(1);

    final state = controller.state;
    expect(state.failure, LearningGenerationFailureKind.network);
    expect(state.busy, isFalse);
    expect(state.phase, LearningGenerationPhase.ready);
    expect(state.draft, isNotNull);
    expect(state.draft!.file.packs.single.words[1].headword, 'reservation');
    expect(state.canImport, isTrue);
    expect(state.draftFailure, LearningGenerationFailureKind.network);

    generator.reviewError = null;
    await controller.reReviewWord(1);
    expect(controller.state.draftFailure, isNull);
  });

  test('a successful draft edit clears a stale re-review failure', () async {
    buildController();
    await controller.start(materialFile());
    controller.state = controller.state.copyWith(
      draftFailure: LearningGenerationFailureKind.server,
    );

    controller.updatePackMetadata(title: '新标题');

    expect(controller.state.draftFailure, isNull);
  });

  test('restoreDraft keeps the corrupt-backup flag across validation', () {
    buildController();
    final restored = LearningGenerationDraft(
      source: fakeExtractedMaterial('restored source'),
      chunks: const [LearningMaterialChunk(index: 0, text: 'restored source')],
      reviewedChunks: const [],
      file: LearningContentFile(
        packs: [
          LearningPack(
            id: 'pack.restored',
            version: 1,
            title: '恢复的资料包',
            language: const LearningLanguage(code: 'en', name: '英语'),
            words: const [],
          ),
        ],
      ),
      notices: const [],
      wordChunkIndex: const {},
      reviewChangedCount: 0,
    );

    controller.restoreDraft(restored, draftRestoredFromBackup: true);

    // validateDraft() runs inside restoreDraft; the fallback flag must
    // survive it so the confirm page can render the notice.
    expect(controller.state.draftRestoredFromBackup, isTrue);
    controller.validateDraft();
    expect(controller.state.draftRestoredFromBackup, isTrue);
    controller.updatePackMetadata(title: '再次编辑');
    expect(controller.state.draftRestoredFromBackup, isTrue);

    // A regular restore clears the flag again.
    controller.restoreDraft(restored);
    expect(controller.state.draftRestoredFromBackup, isFalse);
  });
  test('restoreDraft computes review diffs from the persisted chunks', () {
    buildController();
    final restored = LearningGenerationDraft(
      source: fakeExtractedMaterial('restored source'),
      chunks: const [LearningMaterialChunk(index: 0, text: 'restored source')],
      reviewedChunks: const [],
      file: LearningContentFile(
        packs: [
          LearningPack(
            id: 'pack.restored',
            version: 1,
            title: '恢复的资料包',
            language: const LearningLanguage(code: 'en', name: '英语'),
            words: const [],
          ),
        ],
      ),
      notices: const [],
      wordChunkIndex: const {},
      reviewChangedCount: 2,
    );

    controller.restoreDraft(restored);

    expect(controller.state.reviewDiffs, isEmpty);
    expect(controller.state.reviewChangedCount, 0);
    expect(controller.state.draftFailure, isNull);
  });

  test(
    'discard awaits the draft flush before clearing foreground state',
    () async {
      var flushed = false;
      buildController(
        flushDraftBeforeDiscard: () async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          flushed = true;
        },
      );
      await controller.start(materialFile());

      await controller.discard();

      expect(flushed, isTrue);
      expect(controller.state.phase, LearningGenerationPhase.idle);
      expect(controller.state.draft, isNull);
    },
  );
  group('confirmImport traces', () {
    test('finishes generationConfirm on a successful import', () async {
      final trace = _RecordingTraceHandle();
      buildController(onTrace: (name, context) => trace);
      await controller.start(materialFile());

      await controller.confirmImport();

      expect(trace.finishCalls, 1);
      expect(trace.cancelCalls, 0);
      expect(
        trace.finishContext['wordCountBucket'],
        PerformanceQuantityBucket.small,
      );
    });

    test('finishes generationConfirm when conflicts pause the flow', () async {
      final trace = _RecordingTraceHandle();
      buildController(onTrace: (name, context) => trace);
      await controller.start(materialFile());
      final pack = controller.state.draft!.file.packs.single;
      library.preview = ContentImportPreview(
        file: controller.state.draft!.file,
        conflicts: [
          PackImportConflict(
            pack: pack,
            existing: null,
            hasProgress: false,
            isBuiltin: false,
            allowedChoices: const {
              PackConflictChoice.replace,
              PackConflictChoice.keepBoth,
              PackConflictChoice.skip,
            },
          ),
        ],
      );

      await controller.confirmImport();

      expect(
        controller.state.phase,
        LearningGenerationPhase.awaitingImportConflicts,
      );
      expect(trace.finishCalls, 1);
      expect(trace.cancelCalls, 0);
    });

    test('cancels generationConfirm when the import fails', () async {
      final trace = _RecordingTraceHandle();
      buildController(onTrace: (name, context) => trace);
      await controller.start(materialFile());
      library.failApply = true;

      await controller.confirmImport();

      expect(trace.finishCalls, 0);
      expect(trace.cancelCalls, 1);
    });
  });

  group('confirmImport', () {
    test('applies the validated file through the library', () async {
      buildController();
      await controller.start(materialFile());

      await controller.confirmImport();

      expect(library.previewCalls, 1);
      expect(library.applyCalls, 1);
      expect(controller.state.phase, LearningGenerationPhase.success);
      expect(controller.state.busy, isFalse);
    });

    test('persistence preflight failure prevents content apply', () async {
      buildController(prepareImportPersistence: () async => false);
      await controller.start(materialFile());

      await controller.confirmImport();

      expect(library.previewCalls, 1);
      expect(library.applyCalls, 0);
      // Import failures are recoverable: the ready draft stays importable.
      expect(controller.state.phase, LearningGenerationPhase.ready);
      expect(controller.state.failure, LearningGenerationFailureKind.unknown);
      expect(controller.state.draft, isNotNull);
      expect(controller.state.canImport, isTrue);
    });

    test('cleanup failure after apply keeps import success', () async {
      buildController(
        prepareImportPersistence: () async => true,
        cleanupImportedTask: () async {
          throw StateError('cleanup failed');
        },
      );
      await controller.start(materialFile());

      await controller.confirmImport();

      expect(library.applyCalls, 1);
      expect(controller.state.phase, LearningGenerationPhase.success);
      expect(controller.state.failure, isNull);
    });
    test('successful import drops raw source and chunk context', () async {
      buildController();
      await controller.start(materialFile());
      final importedWords =
          controller.state.draft!.file.packs.single.words.length;

      await controller.confirmImport();

      final state = controller.state;
      expect(state.phase, LearningGenerationPhase.success);
      expect(state.source!.text, isEmpty);
      expect(state.draft!.source.text, isEmpty);
      expect(state.draft!.chunks, isEmpty);
      expect(state.draft!.reviewedChunks, isEmpty);
      expect(state.draft!.file.packs.single.words, hasLength(importedWords));
    });

    test('successful import captures the summary before success', () async {
      buildController();
      await controller.start(materialFile());

      GeneratedPackImportSummary? summaryAtSuccess;
      controller.addListener((state) {
        if (state.phase == LearningGenerationPhase.success) {
          summaryAtSuccess = state.importSummary;
        }
      });
      await controller.confirmImport();

      expect(controller.state.phase, LearningGenerationPhase.success);
      expect(summaryAtSuccess, isNotNull);
      expect(summaryAtSuccess!.coverage, GeneratedPackPlanCoverage.none);
      expect(summaryAtSuccess!.matchingWordCount, 0);
      expect(summaryAtSuccess!.wordCount, greaterThan(0));
    });

    test(
      'skipped conflict packs are excluded from the import summary',
      () async {
        buildController();
        await controller.start(materialFile());
        final pack = controller.state.draft!.file.packs.single;
        library.preview = ContentImportPreview(
          file: controller.state.draft!.file,
          conflicts: [
            PackImportConflict(
              pack: pack,
              existing: null,
              hasProgress: false,
              isBuiltin: false,
              allowedChoices: const {
                PackConflictChoice.replace,
                PackConflictChoice.keepBoth,
                PackConflictChoice.skip,
              },
            ),
          ],
        );
        await controller.confirmImport();
        controller.chooseImportConflict(pack.id, PackConflictChoice.skip);
        await controller.confirmImport();

        expect(controller.state.phase, LearningGenerationPhase.success);
        final summary = controller.state.importSummary;
        expect(summary, isNotNull);
        // The user skipped the conflicting pack: nothing was imported.
        expect(summary!.wordCount, 0);
        expect(summary.questionCount, 0);
        expect(library.lastChoices[pack.id], PackConflictChoice.skip);
      },
    );
    test('no conflict path applies with empty choices', () async {
      buildController();
      await controller.start(materialFile());
      library.preview = ContentImportPreview(
        file: controller.state.draft!.file,
        conflicts: const [],
      );

      await controller.confirmImport();

      expect(library.lastChoices, isEmpty);
    });

    test('conflict path waits for choices before applying', () async {
      buildController();
      await controller.start(materialFile());
      final pack = controller.state.draft!.file.packs.single;
      library.preview = ContentImportPreview(
        file: controller.state.draft!.file,
        conflicts: [
          PackImportConflict(
            pack: pack,
            existing: null,
            hasProgress: false,
            isBuiltin: false,
            allowedChoices: const {
              PackConflictChoice.replace,
              PackConflictChoice.keepBoth,
              PackConflictChoice.skip,
            },
          ),
        ],
      );

      await controller.confirmImport();

      expect(
        controller.state.phase,
        LearningGenerationPhase.awaitingImportConflicts,
      );
      expect(controller.state.conflictPreview, isNotNull);
      expect(library.applyCalls, 0);
      expect(controller.state.canImport, isFalse);

      controller.chooseImportConflict(pack.id, PackConflictChoice.replace);
      expect(controller.state.canImport, isTrue);

      await controller.confirmImport();

      expect(library.lastChoices[pack.id], PackConflictChoice.replace);
      expect(controller.state.phase, LearningGenerationPhase.success);
    });

    test('confirmImport waits while any conflict choice is missing', () async {
      buildController();
      await controller.start(materialFile());
      final pack = controller.state.draft!.file.packs.single;
      library.preview = ContentImportPreview(
        file: controller.state.draft!.file,
        conflicts: [
          PackImportConflict(
            pack: pack,
            existing: null,
            hasProgress: false,
            isBuiltin: false,
            allowedChoices: const {
              PackConflictChoice.replace,
              PackConflictChoice.keepBoth,
              PackConflictChoice.skip,
            },
          ),
        ],
      );
      await controller.confirmImport();
      expect(library.applyCalls, 0);

      await controller.confirmImport();

      expect(library.applyCalls, 0);
      expect(
        controller.state.phase,
        LearningGenerationPhase.awaitingImportConflicts,
      );
    });

    test(
      'choices for unknown pack ids do not complete the conflict set',
      () async {
        buildController();
        await controller.start(materialFile());
        final pack = controller.state.draft!.file.packs.single;
        library.preview = ContentImportPreview(
          file: controller.state.draft!.file,
          conflicts: [
            PackImportConflict(
              pack: pack,
              existing: null,
              hasProgress: false,
              isBuiltin: false,
              allowedChoices: const {
                PackConflictChoice.replace,
                PackConflictChoice.keepBoth,
                PackConflictChoice.skip,
              },
            ),
          ],
        );
        await controller.confirmImport();

        controller.chooseImportConflict(
          'not-a-conflict-pack',
          PackConflictChoice.replace,
        );
        expect(controller.state.canImport, isFalse);

        await controller.confirmImport();

        expect(library.applyCalls, 0);
        expect(
          controller.state.phase,
          LearningGenerationPhase.awaitingImportConflicts,
        );
      },
    );

    test('import failure keeps the ready draft importable', () async {
      buildController();
      await controller.start(materialFile());
      library.failApply = true;

      await controller.confirmImport();

      // The failed import never becomes a terminal failure: the draft stays
      // ready and the user can retry the import without regenerating.
      expect(controller.state.phase, LearningGenerationPhase.ready);
      expect(
        controller.state.failure,
        LearningGenerationFailureKind.importFailed,
      );
      expect(controller.state.draft, isNotNull);
      expect(controller.state.canImport, isTrue);
      expect(library.applyCalls, 1);
      final packRows = await db.select(db.learningPacks).get();
      expect(packRows, isEmpty);

      library.failApply = false;
      await controller.confirmImport();
      expect(controller.state.phase, LearningGenerationPhase.success);
    });

    test(
      'import failure keeps conflict preview and choices for retry',
      () async {
        buildController();
        await controller.start(materialFile());
        final pack = controller.state.draft!.file.packs.single;
        library.preview = ContentImportPreview(
          file: controller.state.draft!.file,
          conflicts: [
            PackImportConflict(
              pack: pack,
              existing: null,
              hasProgress: false,
              isBuiltin: false,
              allowedChoices: const {
                PackConflictChoice.replace,
                PackConflictChoice.keepBoth,
                PackConflictChoice.skip,
              },
            ),
          ],
        );
        await controller.confirmImport();
        controller.chooseImportConflict(pack.id, PackConflictChoice.keepBoth);
        library.failApply = true;

        await controller.confirmImport();

        expect(
          controller.state.phase,
          LearningGenerationPhase.awaitingImportConflicts,
        );
        expect(controller.state.conflictPreview, isNotNull);
        expect(controller.state.conflictChoices[pack.id], isNotNull);
        expect(
          controller.state.failure,
          LearningGenerationFailureKind.importFailed,
        );
        expect(controller.state.canImport, isTrue);

        library.failApply = false;
        await controller.confirmImport();
        expect(controller.state.phase, LearningGenerationPhase.success);
        expect(library.lastChoices[pack.id], PackConflictChoice.keepBoth);
      },
    );

    test('in-transaction failure rolls the real apply back', () async {
      buildController();
      await controller.start(materialFile());
      library.failApplyInsideTransaction = true;

      await controller.confirmImport();

      // The rolled-back import stays recoverable instead of terminal.
      expect(controller.state.phase, LearningGenerationPhase.ready);
      expect(
        controller.state.failure,
        LearningGenerationFailureKind.importFailed,
      );
      expect(controller.state.draft, isNotNull);
      expect(controller.state.canImport, isTrue);
      // The real apply wrote inside its own transaction before failing; the
      // production rollback must leave no partial pack behind.
      final packRows = await db.select(db.learningPacks).get();
      expect(packRows, isEmpty);
    });

    test(
      'confirmImport outside ready and conflict phases is a no-op',
      () async {
        buildController();

        await controller.confirmImport();

        expect(library.previewCalls, 0);
        expect(library.applyCalls, 0);
        expect(controller.state.phase, LearningGenerationPhase.idle);
      },
    );
  });

  test(
    'same-selection generated pack import does not change today new items',
    () async {
      // Keep the shared setUp/tearDown controller contract satisfied; this test
      // drives the production provider instead.
      buildController();
      final clock = FixedLearningClock(DateTime.utc(2026, 10, 27));

      // Seed one selected material and a current plan, then prepare today's
      // frozen queue like the real preparation entry point does.
      final seedPreview = await library.previewContentImport(
        LearningContentFile(packs: [_seedPack()]),
      );
      await library.applyContentImport(
        ContentImportPlan.fromPreview(seedPreview),
      );
      final plan = await library.savePlan(
        materialIds: const ['source.business'],
        languageCode: 'en',
        dailyNewCount: 10,
      );
      final seedStudy = StudyRepository(db, clock: clock, library: library);
      await seedStudy.loadOrCreateDay(plan: plan, clock: clock);
      final localDate = clock.localDate(clock.nowUtc());
      final before = await seedStudy.loadPreparedDay(
        plan: plan,
        localDate: localDate,
      );
      final beforeKeys = before!.newItems
          .map((item) => item.wordKey)
          .toList(growable: false);
      expect(beforeKeys, isNotEmpty);

      final studySpy = _CountingStudyRepository(
        db,
        clock: clock,
        library: library,
      );
      final service = LearningGenerationService(
        reader: FakeLearningMaterialReader(
          extracted: fakeExtractedMaterial(twoChunkText),
        ),
        chunker: const LearningMaterialChunker(targetChars: 20),
        generator: FakeLearningMaterialGenerator(),
        merger: GeneratedPackMerger(library: library),
        uuid: SequentialUuid(),
        clock: clock,
      );
      final taskController = FakeLearningGenerationTaskController(
        initialSnapshot: fakeTaskSnapshot(),
      );
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          learningClockProvider.overrideWithValue(clock),
          libraryRepositoryProvider.overrideWithValue(library),
          studyRepositoryProvider.overrideWithValue(studySpy),
          learningGenerationServiceProvider.overrideWithValue(service),
          learningGenerationTaskStoreProvider.overrideWithValue(
            FakeLearningGenerationTaskStore(),
          ),
          learningGenerationTaskControllerProvider.overrideWith(
            (ref) => taskController,
          ),
        ],
      );
      addTearDown(container.dispose);

      final providerController = container.read(
        learningGenerationControllerProvider.notifier,
      );
      await providerController.start(materialFile());
      for (
        var attempt = 0;
        attempt < 100 &&
            providerController.state.phase != LearningGenerationPhase.ready;
        attempt++
      ) {
        await pumpEventQueue(times: 1);
      }
      expect(providerController.state.phase, LearningGenerationPhase.ready);

      await providerController.confirmImport();

      expect(providerController.state.phase, LearningGenerationPhase.success);
      // The import wiring prepares the current day exactly once.
      expect(studySpy.prepareCalls, 1);
      final after = await studySpy.loadPreparedDay(
        plan: plan,
        localDate: localDate,
      );
      expect(
        after!.newItems.map((item) => item.wordKey).toList(growable: false),
        beforeKeys,
      );
    },
  );
}

class _QueueMaterialReader implements LearningMaterialReader {
  _QueueMaterialReader(this.responses);

  final List<Completer<ExtractedLearningMaterial>> responses;
  int calls = 0;

  @override
  Future<ExtractedLearningMaterial> read(PickedDeviceFile file) {
    return responses[calls++].future;
  }
}

/// Real merger that fails the second merge call (the failed-chunk retry).
class _MergeFailsOnRetryMerger extends GeneratedPackMerger {
  _MergeFailsOnRetryMerger({required super.library});

  int mergeCalls = 0;

  @override
  Future<GeneratedPackMergeResult> merge({
    required ExtractedLearningMaterial source,
    required List<ReviewedChunkDraft> chunks,
    required String packId,
    required DateTime exportedAt,
    LearningLanguage? language,
  }) async {
    mergeCalls++;
    if (mergeCalls == 2) {
      throw LearningGenerationException(LearningGenerationFailureKind.server);
    }
    return super.merge(
      source: source,
      chunks: chunks,
      packId: packId,
      exportedAt: exportedAt,
      language: language,
    );
  }
}

class _SeedableLearningGenerationTaskController
    extends LearningGenerationTaskController {
  _SeedableLearningGenerationTaskController({
    required super.store,
    required super.backgroundService,
  });

  void seed(LearningGenerationTaskSnapshot snapshot) {
    state = LearningGenerationTaskState(snapshot: snapshot);
  }
}

final class _RecordingTraceHandle implements PerformanceTraceHandle {
  int finishCalls = 0;
  int cancelCalls = 0;
  Map<String, Object?> finishContext = const {};

  @override
  void finish({Map<String, Object?> context = const {}}) {
    finishCalls++;
    finishContext = context;
  }

  @override
  void cancel({Map<String, Object?> context = const {}}) {
    cancelCalls++;
  }
}

ChunkWordDraft _copyChunkWord(ChunkWordDraft word, List<String> definitions) {
  return ChunkWordDraft(
    headword: word.headword,
    definitions: definitions,
    senseKey: word.senseKey,
    forms: word.forms,
    questions: word.questions,
    reading: word.reading,
    partOfSpeech: word.partOfSpeech,
    examples: word.examples,
  );
}

ChunkWordDraft _chunkDraftFromWord(LearningWord word) {
  return ChunkWordDraft(
    headword: word.headword,
    definitions: word.definitions,
    senseKey: word.senseKey,
    forms: word.forms,
    questions: [
      for (final question in word.questions)
        ChunkQuestionDraft(
          type: question.type,
          stem: question.stem,
          answers: question.answers,
          options: question.options,
          explanation: question.explanation,
          caseSensitive: question.caseSensitive,
          formKey: question.formKey,
        ),
    ],
    reading: word.reading,
    partOfSpeech: word.partOfSpeech,
    examples: word.examples,
  );
}

class _ManualReReviewGenerator extends FakeLearningMaterialGenerator {
  _ManualReReviewGenerator({super.failures});

  WordReviewResult Function(LearningMaterialChunk chunk, ChunkWordDraft word)?
  onInitialReview;
  WordReviewResult Function(LearningMaterialChunk chunk, ChunkWordDraft word)?
  onVerificationReview;
  Object? reviewError;
  List<StructuredLlmCallKind> reviewFallbacks = const [];
  Object? coreError;
  List<Object> coreErrors = const [];
  ChunkWordDraft? correctedWord;

  int componentReviewCalls = 0;
  int coreCalls = 0;
  int questionCalls = 0;
  int fullWordReviewCalls = 0;
  ChunkWordDraft? lastReviewedWord;

  @override
  Future<WordReviewResult> reviewAssembledWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    componentReviewCalls++;
    lastReviewedWord = word;
    onCall?.call(StructuredLlmCallKind.primary);
    for (final fallback in reviewFallbacks) {
      onCall?.call(fallback);
    }
    final error = reviewError;
    if (error != null) {
      reviewError = null;
      throw error;
    }
    final handler = componentReviewCalls == 1
        ? onInitialReview
        : onVerificationReview;
    return handler?.call(chunk, word) ??
        const WordReviewResult(verdict: WordReviewVerdict.ok, findings: []);
  }

  @override
  Future<WordCoreDraft> generateWordCore({
    required LearningMaterialChunk chunk,
    required ExtractedWord word,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    coreCalls++;
    onCall?.call(StructuredLlmCallKind.primary);
    if (coreErrors.isNotEmpty) {
      final failure = coreErrors.removeAt(0);
      if (failure is LearningGenerationException) {
        throw failure;
      }
      throw failure;
    }
    final singleFailure = coreError;
    if (singleFailure != null) {
      coreError = null;
      throw singleFailure;
    }
    final source = correctedWord ?? lastReviewedWord;
    if (source == null) {
      throw StateError('No word available for core regeneration.');
    }
    return WordCoreDraft(
      headword: source.headword,
      reading: source.reading,
      partOfSpeech: source.partOfSpeech,
      definitions: source.definitions,
      examples: source.examples,
      senseKey: source.senseKey,
      baseForm: source.forms.firstWhere(
        (form) => form.key == 'base',
        orElse: () => source.forms.first,
      ),
      alternateForms: source.forms.where((form) => form.key != 'base').toList(),
    );
  }

  @override
  Future<QuestionBatchDecodeResult> generateQuestions({
    required LearningMaterialChunk chunk,
    required WordCoreDraft core,
    required Set<String> targetFormKeys,
    required List<ChunkQuestionDraft> existingQuestions,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    questionCalls++;
    onCall?.call(StructuredLlmCallKind.primary);
    final source = correctedWord ?? lastReviewedWord;
    if (source == null) {
      throw StateError('No word available for question regeneration.');
    }
    return QuestionBatchDecodeResult(
      questions: source.questions,
      rejected: const [],
    );
  }

  @override
  Future<ChunkWordDraft> reviewWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    fullWordReviewCalls++;
    return word;
  }
}

LearningWord _seedWord(String id, String headword) {
  return LearningWord(
    id: id,
    headword: headword,
    senseKey: 'seed-$id',
    forms: [LearningForm(key: 'base', text: headword)],
    definitions: const ['释义'],
    questions: [
      LearningQuestion(
        id: '$id.dictation',
        type: LearningQuestionType.dictation,
        stem: 'Spell $headword.',
        answers: [headword],
      ),
      LearningQuestion(
        id: '$id.base.fill',
        type: LearningQuestionType.fillBlank,
        stem: 'Write the base form: ___',
        formKey: 'base',
        answers: [headword],
      ),
      LearningQuestion(
        id: '$id.base.spell',
        type: LearningQuestionType.dictation,
        stem: 'Spell the base form: ___',
        formKey: 'base',
        answers: [headword],
      ),
    ],
  );
}

LearningPack _seedPack() {
  return LearningPack(
    id: 'source.business',
    version: 1,
    title: 'Business',
    language: const LearningLanguage(code: 'en', name: 'English'),
    words: [_seedWord('seed.meeting', 'meeting')],
  );
}

class _CountingStudyRepository extends StudyRepository {
  // ignore: use_super_parameters
  _CountingStudyRepository(
    AppDatabase database, {
    required LearningClock clock,
    required LearningLibraryRepository library,
  }) : super(database, clock: clock, library: library);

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
