import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_chunk_scheduler.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_store.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/validation_issue_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  const scheduler = LearningGenerationChunkScheduler();
  const fastRetry = GenerationRetryPolicy(
    retryDelay: Duration(milliseconds: 1),
  );

  test('definite pre-send network failure retries once and resumes', () async {
    final generator = _TestGenerator(
      generationFailures: {
        0: [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
      emitCompatibilityFallback: true,
    );
    final progress = <LearningGenerationTaskProgress>[];

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: progress.add,
      cancelToken: CancelToken(),
    );

    expect(generator.generateWordCalls, 2);
    expect(generator.extractCalls, 1);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(
      result
          .chunkCheckpoints[0]
          .wordStates
          .single
          .componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
      1,
    );
    expect(result.chunkCheckpoints[0].wordStates.single.failure, isNull);
    expect(result.chunkCheckpoints[0].failure, isNull);
    expect(result.callCounts.countFor(GenerationCallCategory.extraction), 1);
    expect(result.callCounts.countFor(GenerationCallCategory.wordCore), 2);
    expect(result.callCounts.countFor(GenerationCallCategory.wordReview), 1);
    expect(result.callCounts.countFor(GenerationCallCategory.networkRetry), 1);
    expect(
      result.callCounts.countFor(GenerationCallCategory.compatibilityFallback),
      5,
    );
    final retryProgress = progress.firstWhere(
      (value) => value.retryingChunks.contains(0),
    );
    expect(retryProgress.currentChunkIndex, 0);
    expect(retryProgress.nextAutoRetryAt, isNotNull);
  });

  test('schema failure persists validation issue details', () async {
    final generator = _TestGenerator(
      generationFailures: {
        0: [
          LearningGenerationException(
            LearningGenerationFailureKind.server,
            issues: const [
              LearningValidationError(
                path: 'words[0].questions[1]',
                message: '缺少答案',
              ),
            ],
          ),
        ],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(result.chunkCheckpoints.single.failure, isNotNull);
    expect(
      result.chunkCheckpoints.single.failure!.issues.single.path,
      'words[0].questions[1]',
    );
    expect(
      result.chunkCheckpoints.single.failure!.issues.single.message,
      '缺少答案',
    );
  });

  test(
    'interrupted scheduler pauses with checkpoints instead of cancelling',
    () async {
      final generator = _TestGenerator(
        generationFailures: {
          0: [
            LearningGenerationException(LearningGenerationFailureKind.network),
          ],
        },
      );
      final control = LearningGenerationTaskControl();
      final cancelToken = CancelToken();
      final started = Completer<void>();

      final future = scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: control,
        onProgress: (_) {
          if (!started.isCompleted) {
            started.complete();
          }
        },
        cancelToken: cancelToken,
      );
      await started.future;
      // Graceful foreground-service teardown: interrupt, not user cancel.
      control.requestInterrupt();
      cancelToken.cancel();

      final result = await future;

      expect(result.phase, LearningGenerationTaskPhase.paused);
      expect(
        result.failureKind,
        isNot(LearningGenerationFailureKind.cancelled),
      );
      expect(result.runningChunkIndices, isEmpty);
    },
  );

  test('interrupted retry wait stays retryScheduled for recovery', () async {
    final generator = _TestGenerator(
      generationFailures: {
        0: [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
    );
    final control = LearningGenerationTaskControl();
    final cancelToken = CancelToken();
    final sawWait = Completer<void>();

    final future = scheduler.run(
      snapshot: _snapshot(
        total: 1,
        retryPolicy: const GenerationRetryPolicy(
          retryDelay: Duration(hours: 1),
        ),
      ),
      generator: generator,
      store: _MemoryTaskStore(),
      control: control,
      onProgress: (progress) {
        if (progress.nextAutoRetryAt != null && !sawWait.isCompleted) {
          sawWait.complete();
        }
      },
      cancelToken: cancelToken,
    );
    await sawWait.future;
    control.requestInterrupt();
    cancelToken.cancel();

    final result = await future;

    expect(result.phase, LearningGenerationTaskPhase.retryScheduled);
    expect(result.progress.retryingChunks, {0});
    expect(result.chunkCheckpoints[0].nextAutoRetryAt, isNotNull);
  });
  test('phase callback reports the persisted retry-wait phase', () async {
    final generator = _TestGenerator(
      generationFailures: {
        0: [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
    );
    final phases = <LearningGenerationTaskPhase>[];

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      onPhase: phases.add,
      cancelToken: CancelToken(),
    );

    expect(phases, contains(LearningGenerationTaskPhase.retryScheduled));
    expect(phases.last, LearningGenerationTaskPhase.awaitingMerge);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
  });
  test('send timeout pauses without a second request', () async {
    final generator = _TestGenerator(
      generationFailures: {
        0: [LearningGenerationException(LearningGenerationFailureKind.network)],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.generateWordCalls, 1);
    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(result.failedChunkIndices, {0});
    expect(
      result.chunkCheckpoints[0].wordStates.single.networkAutoRetriesUsed,
      0,
    );
    expect(
      result.chunkCheckpoints[0].failure?.category,
      GenerationFailureCategory.networkUncertain,
    );
    expect(result.callCounts.countFor(GenerationCallCategory.networkRetry), 0);
  });

  for (final kind in [
    LearningGenerationFailureKind.rateLimited,
    LearningGenerationFailureKind.server,
  ]) {
    test('${kind.name} failures are not automatically retried', () async {
      final generator = _TestGenerator(
        generationFailures: {
          0: [LearningGenerationException(kind)],
        },
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(generator.generateWordCalls, 1);
      expect(result.phase, LearningGenerationTaskPhase.paused);
      expect(
        result.chunkCheckpoints[0].wordStates.single.networkAutoRetriesUsed,
        0,
      );
    });
  }

  test(
    'stop waiting exits to paused without consuming the retry request',
    () async {
      final control = LearningGenerationTaskControl();
      final sawRetry = Completer<void>();
      final generator = _TestGenerator(
        generationFailures: {
          0: [
            LearningGenerationException(
              LearningGenerationFailureKind.network,
              requestDefinitelyNotSent: true,
            ),
          ],
        },
      );
      final future = scheduler.run(
        snapshot: _snapshot(
          total: 1,
          retryPolicy: const GenerationRetryPolicy(
            retryDelay: Duration(hours: 1),
          ),
        ),
        generator: generator,
        store: _MemoryTaskStore(),
        control: control,
        onProgress: (progress) {
          if (progress.nextAutoRetryAt != null && !sawRetry.isCompleted) {
            sawRetry.complete();
          }
        },
        cancelToken: CancelToken(),
      );

      await sawRetry.future;
      control.requestStopAutoRetry();
      final result = await future;

      expect(result.phase, LearningGenerationTaskPhase.paused);
      expect(generator.generateWordCalls, 1);
      expect(result.chunkCheckpoints[0].nextAutoRetryAt, isNull);
      expect(result.chunkCheckpoints[0].failure, isNotNull);
      expect(result.progress.retryingChunks, isEmpty);
    },
  );

  test('review network retry resumes only the review stage', () async {
    final generator = _TestGenerator(
      reviewFailures: {
        0: [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.generateWordCalls, 1);
    expect(generator.reviewWordCalls, 2);
    expect(generator.repairCalls, 0);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(
      result
          .chunkCheckpoints[0]
          .wordStates
          .single
          .componentNetworkAutoRetriesUsed[WordGenerationComponent.review],
      1,
    );
  });

  test('persists the initial draft before a failed review', () async {
    final generator = _TestGenerator(
      reviewFailures: {
        0: [LearningGenerationException(LearningGenerationFailureKind.server)],
      },
    );
    final store = _MemoryTaskStore();

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: store,
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(result.chunkCheckpoints[0].wordStates.single.initial, isNotNull);
    expect(result.chunkCheckpoints[0].wordStates.single.reviewed, isNull);
    expect(
      result.chunkCheckpoints[0].failure?.stage,
      LearningGenerationStage.reviewing,
    );
    expect(
      store.writes.any(
        (snapshot) =>
            snapshot.chunkCheckpoints[0].wordStates.length == 1 &&
            snapshot.chunkCheckpoints[0].wordStates.single.initial != null &&
            snapshot.chunkCheckpoints[0].reviewedDraft == null,
      ),
      isTrue,
    );
  });

  test('a paused review resumes from its saved initial draft', () async {
    final firstGenerator = _TestGenerator(
      reviewFailures: {
        0: [LearningGenerationException(LearningGenerationFailureKind.server)],
      },
    );
    final paused = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: firstGenerator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );
    final resumeGenerator = _TestGenerator();

    final resumed = await scheduler.run(
      snapshot: paused,
      generator: resumeGenerator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(resumeGenerator.generateWordCalls, 0);
    expect(resumeGenerator.reviewWordCalls, 1);
    expect(resumed.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(resumed.chunkCheckpoints[0].reviewedDraft, isNotNull);
  });

  test(
    'component repair context resumes after an availability failure',
    () async {
      const repair = WordComponentRepair(
        component: WordGenerationComponent.core,
        invalidRawText: 'not json',
        errors: [
          LearningValidationError(path: 'core', message: 'Invalid word core.'),
        ],
      );
      final initialSnapshot = _snapshot(
        total: 1,
        checkpoints: [
          GenerationChunkCheckpoint(
            index: 0,
            extraction: _extractionWith(['word0']),
            wordStates: [
              const GenerationWordCheckpoint(
                word: ExtractedWord(headword: 'word0'),
                repairContexts: [repair],
              ),
            ],
          ),
        ],
      );
      final firstGenerator = _TestGenerator(
        coreFailures: [LearningGenerationFailureKind.server],
      );

      final result = await scheduler.run(
        snapshot: initialSnapshot,
        generator: firstGenerator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.paused);
      expect(
        result.chunkCheckpoints[0].wordStates.single.repairContexts.single,
        same(repair),
      );
      expect(result.chunkCheckpoints[0].wordStates.single.initial, isNull);
      expect(firstGenerator.coreAttempts, 1);
      expect(firstGenerator.coreRepairCalls, 1);
      expect(firstGenerator.repairCalls, 1);
      expect(
        firstGenerator.callCounts.countFor(
          GenerationCallCategory.wordGenerationRepair,
        ),
        1,
      );

      final resumeGenerator = _TestGenerator();
      final resumed = await scheduler.run(
        snapshot: result,
        generator: resumeGenerator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(resumeGenerator.coreAttempts, 1);
      expect(resumeGenerator.reviewWordCalls, 1);
      expect(resumeGenerator.coreRepairCalls, 1);
      expect(resumed.chunkCheckpoints[0].reviewedDraft, isNotNull);
      expect(
        resumed.chunkCheckpoints[0].wordStates.single.repairContexts,
        isEmpty,
      );
    },
  );

  test(
    'persisted component repair resumes up to cap through JSON restart',
    () async {
      const repair = WordComponentRepair(
        component: WordGenerationComponent.core,
        invalidRawText: 'not json',
        errors: [
          LearningValidationError(path: 'core', message: 'Invalid word core.'),
        ],
      );
      final initial = _snapshot(
        total: 1,
        checkpoints: [
          GenerationChunkCheckpoint(
            index: 0,
            extraction: _extractionWith(['word0']),
            wordStates: [
              const GenerationWordCheckpoint(
                word: ExtractedWord(headword: 'word0'),
                repairContexts: [repair],
              ),
            ],
          ),
        ],
      );

      final first = await scheduler.run(
        snapshot: initial,
        generator: _TestGenerator(
          coreFailures: [LearningGenerationFailureKind.server],
        ),
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );
      expect(first.phase, LearningGenerationTaskPhase.paused);
      expect(_firstWordJson(first)['componentRepairResumeCounts'], {'core': 1});

      final second = await scheduler.run(
        snapshot: LearningGenerationTaskSnapshot.fromJson(first.toJson()),
        generator: _TestGenerator(
          coreFailures: [LearningGenerationFailureKind.server],
        ),
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );
      expect(second.phase, LearningGenerationTaskPhase.paused);
      expect(_firstWordJson(second)['componentRepairResumeCounts'], {
        'core': 2,
      });
      expect(
        second.chunkCheckpoints.single.wordStates.single.repairContexts,
        isNotEmpty,
      );
    },
  );

  test('capped component repair clears before the next fresh retry', () async {
    final initial = _snapshotWithResumeCount(
      _snapshot(
        total: 1,
        checkpoints: [
          GenerationChunkCheckpoint(
            index: 0,
            extraction: _extractionWith(['word0']),
            wordStates: [
              const GenerationWordCheckpoint(
                word: ExtractedWord(headword: 'word0'),
                repairContexts: [
                  WordComponentRepair(
                    component: WordGenerationComponent.core,
                    invalidRawText: 'not json',
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
      wordIndex: 0,
      counts: const {'core': 2},
    );
    final generator = _TestGenerator();

    final result = await scheduler.run(
      snapshot: initial,
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.coreRepairCalls, 0);
    expect(generator.coreAttempts, 1);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(result.skippedWords, isEmpty);
    final word = result.chunkCheckpoints.single.wordStates.single;
    expect(word.status, GenerationWordStatus.completed);
    expect(word.repairContexts, isEmpty);
    expect(word.componentRepairResumeCounts, isEmpty);
  });

  test(
    'resume-cap cleanup preserves completed and skipped neighbors',
    () async {
      final completed = _word('alpha');
      final initial = _snapshotWithResumeCount(
        _snapshot(
          total: 1,
          checkpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              extraction: _extractionWith(['alpha', 'beta', 'gamma']),
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'alpha'),
                  initial: completed,
                  reviewed: completed,
                  status: GenerationWordStatus.completed,
                ),
                const GenerationWordCheckpoint(
                  word: ExtractedWord(headword: 'beta'),
                  repairContexts: [
                    WordComponentRepair(
                      component: WordGenerationComponent.core,
                      invalidRawText: 'not json',
                    ),
                  ],
                ),
                const GenerationWordCheckpoint(
                  word: ExtractedWord(headword: 'gamma'),
                  status: GenerationWordStatus.skipped,
                  skipReason: WordSkipReason.coreInvalid,
                ),
              ],
            ),
          ],
        ),
        wordIndex: 1,
        counts: const {'core': 2},
      );
      final generator = _TestGenerator();

      final result = await scheduler.run(
        snapshot: initial,
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(generator.callLog, isNot(contains('generate 0:alpha')));
      expect(generator.callLog, isNot(contains('generate 0:gamma')));
      expect(generator.callLog, ['generate 0:beta', 'review 0:beta']);
      expect(generator.coreRepairCalls, 0);

      final states = result.chunkCheckpoints.single.wordStates;
      expect(states[0].status, GenerationWordStatus.completed);
      expect(states[0].reviewed?.headword, 'alpha');
      expect(states[1].status, GenerationWordStatus.completed);
      expect(states[1].reviewed?.headword, 'beta');
      expect(states[1].componentRepairResumeCounts, isEmpty);
      expect(states[2].status, GenerationWordStatus.skipped);
      expect(states[2].skipReason, WordSkipReason.coreInvalid);
      expect(
        result.completedChunks.single.draft.reviewed.words.map(
          (word) => word.headword,
        ),
        ['alpha', 'beta'],
      );
    },
  );

  test(
    'repeated generation repair failures stop repeating the same repair',
    () async {
      const repair = WordComponentRepair(
        component: WordGenerationComponent.core,
        invalidRawText: 'not json',
        errors: [
          LearningValidationError(path: 'core', message: 'Invalid word core.'),
        ],
      );

      // First resume: under the cap, the saved repair context is used once and
      // fails again.
      final first = _snapshot(
        total: 1,
        checkpoints: [
          GenerationChunkCheckpoint(
            index: 0,
            extraction: _extractionWith(['word0']),
            wordStates: [
              const GenerationWordCheckpoint(
                word: ExtractedWord(headword: 'word0'),
                repairContexts: [repair],
              ),
            ],
          ),
        ],
      );
      final firstGenerator = _TestGenerator(
        coreFailures: [LearningGenerationFailureKind.server],
      );
      final pausedOnce = await scheduler.run(
        snapshot: first,
        generator: firstGenerator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(firstGenerator.coreAttempts, 1);
      expect(firstGenerator.coreRepairCalls, 1);
      expect(firstGenerator.repairCalls, 1);
      expect(pausedOnce.phase, LearningGenerationTaskPhase.paused);
      expect(
        pausedOnce.chunkCheckpoints[0].wordStates.single.repairContexts.single,
        isNotNull,
      );

      // Second resume: still under the cap, one more repair of the same
      // context, failing again.
      final secondGenerator = _TestGenerator(
        coreFailures: [
          LearningGenerationFailureKind.invalidJson,
          LearningGenerationFailureKind.schemaInvalid,
        ],
      );
      final pausedTwice = await scheduler.run(
        snapshot: pausedOnce,
        generator: secondGenerator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(secondGenerator.coreRepairCalls, 1);
      expect(secondGenerator.coreAttempts, 2);
      expect(pausedTwice.phase, LearningGenerationTaskPhase.paused);
      expect(
        pausedTwice.failureKind,
        LearningGenerationFailureKind.insufficientGeneratedWords,
      );
      expect(
        pausedTwice.skippedWords.single.reason,
        WordSkipReason.coreInvalid,
      );
      expect(
        pausedTwice.chunkCheckpoints[0].wordStates.single.repairContexts,
        isEmpty,
      );

      // Third resume: the repair budget is exhausted. The poisoned context is
      // discarded and the chunk is generated fresh instead of looping on the
      // identical failing request forever.
      final thirdGenerator = _TestGenerator();
      final recovered = await scheduler.run(
        snapshot: pausedTwice,
        generator: thirdGenerator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(thirdGenerator.coreAttempts, 0);
      expect(recovered.phase, LearningGenerationTaskPhase.paused);
      expect(
        recovered.failureKind,
        LearningGenerationFailureKind.insufficientGeneratedWords,
      );
      expect(
        recovered.chunkCheckpoints[0].wordStates.single.repairContexts,
        isEmpty,
      );
      expect(recovered.chunkCheckpoints[0].reviewedDraft, isNotNull);
    },
  );

  test('legacy review checkpoint does not block component review', () async {
    final initialSnapshot = _snapshot(
      total: 1,
      checkpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          extraction: _extractionWith(['word0']),
          wordStates: [
            GenerationWordCheckpoint(
              word: const ExtractedWord(headword: 'word0'),
              initial: _word('word0'),
            ),
          ],
          repairAttempts: 2,
        ),
      ],
    );
    final generator = _TestGenerator();

    final result = await scheduler.run(
      snapshot: initialSnapshot,
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.repairCalls, 0);
    expect(generator.reviewWordCalls, 1);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(
      result.chunkCheckpoints[0].wordStates.single.repairContexts,
      isEmpty,
    );
    expect(result.chunkCheckpoints[0].reviewedDraft, isNotNull);
  });

  test(
    'component repair context is persisted when the repair call pauses',
    () async {
      final generator = _TestGenerator(
        coreFailures: [
          LearningGenerationFailureKind.invalidJson,
          LearningGenerationFailureKind.server,
        ],
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.paused);
      final repair =
          result.chunkCheckpoints[0].wordStates.single.repairContexts.single;
      expect(repair.component, WordGenerationComponent.core);
      expect(repair.invalidRawText, isNotEmpty);
      expect(generator.coreRepairCalls, 1);
      expect(
        result.chunkCheckpoints[0].failure?.stage,
        LearningGenerationStage.repairing,
      );
    },
  );

  test(
    'observer calls are counted and persisted at stage boundaries',
    () async {
      final generator = _TestGenerator(emitCompatibilityFallback: true);
      final store = _MemoryTaskStore();

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: store,
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.callCounts.countFor(GenerationCallCategory.extraction), 1);
      expect(result.callCounts.countFor(GenerationCallCategory.wordCore), 1);
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordQuestions),
        1,
      );
      expect(result.callCounts.countFor(GenerationCallCategory.wordReview), 1);
      expect(
        result.callCounts.countFor(
          GenerationCallCategory.compatibilityFallback,
        ),
        4,
      );
      expect(
        store.writes.any(
          (snapshot) =>
              snapshot.callCounts.countFor(GenerationCallCategory.wordCore) ==
                  1 &&
              snapshot.callCounts.countFor(
                    GenerationCallCategory.wordQuestions,
                  ) ==
                  1 &&
              snapshot.chunkCheckpoints[0].wordStates.single.initial != null,
        ),
        isTrue,
      );
    },
  );

  test(
    'retry wait blocks new chunks while in-flight work completes and persists',
    () async {
      final releaseChunkTwo = Completer<void>();
      final generator = _TestGenerator(
        generationFailures: {
          1: [
            LearningGenerationException(
              LearningGenerationFailureKind.network,
              requestDefinitelyNotSent: true,
            ),
          ],
        },
        generateGates: {2: releaseChunkTwo},
      );
      final store = _MemoryTaskStore();
      final sawRetry = Completer<void>();
      final future = const LearningGenerationChunkScheduler(maxConcurrency: 2)
          .run(
            snapshot: _snapshot(
              total: 4,
              retryPolicy: const GenerationRetryPolicy(
                retryDelay: Duration(milliseconds: 20),
              ),
            ),
            generator: generator,
            store: store,
            control: LearningGenerationTaskControl(),
            onProgress: (progress) {
              if (progress.retryingChunks.contains(1) &&
                  !sawRetry.isCompleted) {
                sawRetry.complete();
              }
            },
            cancelToken: CancelToken(),
          );

      await _waitUntil(() => generator.started.contains(2));
      await sawRetry.future;
      expect(generator.started, isNot(contains(3)));
      expect(
        store.writes.any(
          (snapshot) => snapshot.chunkCheckpoints[2].reviewedDraft != null,
        ),
        isFalse,
      );

      releaseChunkTwo.complete();
      final result = await future;

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(generator.started, contains(3));
      expect(
        store.writes.any(
          (snapshot) =>
              snapshot.phase == LearningGenerationTaskPhase.retryScheduled &&
              snapshot.chunkCheckpoints[2].reviewedDraft != null,
        ),
        isTrue,
      );
    },
  );

  test(
    'late parallel network failures keep their own retry deadlines',
    () async {
      final releaseChunkOne = Completer<void>();
      final releaseChunkTwo = Completer<void>();
      final generator = _TestGenerator(
        generationFailures: {
          1: [
            LearningGenerationException(
              LearningGenerationFailureKind.network,
              requestDefinitelyNotSent: true,
            ),
          ],
          2: [
            LearningGenerationException(
              LearningGenerationFailureKind.network,
              requestDefinitelyNotSent: true,
            ),
          ],
        },
        generateGates: {1: releaseChunkOne, 2: releaseChunkTwo},
      );
      final future = const LearningGenerationChunkScheduler(maxConcurrency: 2)
          .run(
            snapshot: _snapshot(
              total: 3,
              retryPolicy: const GenerationRetryPolicy(
                retryDelay: Duration(milliseconds: 300),
              ),
            ),
            generator: generator,
            store: _MemoryTaskStore(),
            control: LearningGenerationTaskControl(),
            onProgress: (_) {},
            cancelToken: CancelToken(),
          );

      await _waitUntil(
        () => generator.started.contains(1) && generator.started.contains(2),
      );
      releaseChunkOne.complete();
      await _waitUntil(
        () => generator.generationFailureAt[1]?.isNotEmpty ?? false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      releaseChunkTwo.complete();

      final result = await future;
      final firstFailure = generator.generationFailureAt[1]!.single;
      final secondFailure = generator.generationFailureAt[2]!.single;
      final firstRetry = generator.generateStartedAt[1]![1];
      final secondRetry = generator.generateStartedAt[2]![1];

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(
        firstRetry.difference(firstFailure).inMilliseconds,
        greaterThanOrEqualTo(260),
      );
      expect(
        secondRetry.difference(secondFailure).inMilliseconds,
        greaterThanOrEqualTo(260),
      );
      expect(
        secondRetry.difference(firstRetry).inMilliseconds,
        greaterThanOrEqualTo(50),
      );
    },
  );

  test(
    'in-flight permanent pause prevents a queued retry after idle',
    () async {
      final releaseChunkOne = Completer<void>();
      final releaseChunkTwo = Completer<void>();
      final generator = _TestGenerator(
        generationFailures: {
          1: [
            LearningGenerationException(
              LearningGenerationFailureKind.network,
              requestDefinitelyNotSent: true,
            ),
          ],
        },
        reviewFailures: {
          2: [
            LearningGenerationException(LearningGenerationFailureKind.server),
          ],
        },
        generateGates: {1: releaseChunkOne, 2: releaseChunkTwo},
      );
      final future = const LearningGenerationChunkScheduler(maxConcurrency: 2)
          .run(
            snapshot: _snapshot(
              total: 3,
              retryPolicy: const GenerationRetryPolicy(
                retryDelay: Duration(milliseconds: 200),
              ),
            ),
            generator: generator,
            store: _MemoryTaskStore(),
            control: LearningGenerationTaskControl(),
            onProgress: (_) {},
            cancelToken: CancelToken(),
          );

      await _waitUntil(
        () => generator.started.contains(1) && generator.started.contains(2),
      );
      releaseChunkOne.complete();
      await _waitUntil(
        () => generator.generationFailureAt[1]?.isNotEmpty ?? false,
      );
      releaseChunkTwo.complete();

      final result = await future.timeout(const Duration(seconds: 2));

      expect(result.phase, LearningGenerationTaskPhase.paused);
      expect(result.failedChunkIndices, contains(2));
      expect(generator.generateStartedAt[1], hasLength(1));
    },
  );

  test('persisted retryScheduled waits for its checkpoint deadline', () async {
    final deadline = DateTime.now().toUtc().add(
      const Duration(milliseconds: 150),
    );
    final retry = GenerationFailure.fromKind(
      LearningGenerationFailureKind.network,
      stage: LearningGenerationStage.reviewing,
      chunkIndex: 0,
      requestDefinitelyNotSent: true,
    );
    final snapshot =
        _snapshot(
          total: 1,
          checkpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              extraction: _extractionWith(['word0']),
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'word0'),
                  initial: _word('word0'),
                  networkAutoRetriesUsed: 1,
                ),
              ],
              failure: retry,
              nextAutoRetryAt: deadline,
            ),
          ],
        ).copyWith(
          phase: LearningGenerationTaskPhase.retryScheduled,
          progress: LearningGenerationTaskProgress(
            completedChunks: 0,
            totalChunks: 1,
            activeChunks: 0,
            stage: LearningGenerationStage.reviewing,
            currentChunkIndex: 0,
            retryingChunks: const {0},
            nextAutoRetryAt: deadline,
          ),
        );
    final generator = _TestGenerator();

    final result = await scheduler.run(
      snapshot: snapshot,
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.generateWordCalls, 1);
    expect(generator.reviewWordCalls, 1);
    expect(
      generator.reviewStartedAt.single.isBefore(
        deadline.subtract(const Duration(milliseconds: 20)),
      ),
      isFalse,
    );
    expect(result.callCounts.countFor(GenerationCallCategory.networkRetry), 1);
  });

  test('recovered extraction retry inherits chunk 0 language anchor', () async {
    final deadline = DateTime.now().toUtc().add(
      const Duration(milliseconds: 20),
    );
    final retry = GenerationFailure.fromKind(
      LearningGenerationFailureKind.network,
      stage: LearningGenerationStage.extracting,
      chunkIndex: 1,
      requestDefinitelyNotSent: true,
    );
    final snapshot =
        _snapshot(
          total: 2,
          checkpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              extraction: _extractionWith(['word0']),
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'word0'),
                  initial: _word('word0'),
                  reviewed: _word('word0'),
                ),
              ],
              initialDraft: _draft(0),
              reviewedDraft: _reviewed(0),
            ),
            GenerationChunkCheckpoint(
              index: 1,
              failure: retry,
              nextAutoRetryAt: deadline,
            ),
          ],
        ).copyWith(
          phase: LearningGenerationTaskPhase.retryScheduled,
          progress: LearningGenerationTaskProgress(
            completedChunks: 1,
            totalChunks: 2,
            activeChunks: 0,
            stage: LearningGenerationStage.extracting,
            currentChunkIndex: 1,
            retryingChunks: const {1},
            nextAutoRetryAt: deadline,
          ),
        );
    final generator = _TestGenerator();

    final result = await scheduler.run(
      snapshot: snapshot,
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.extractCalls, 1);
    // Chunk 0 completed before the failure, so its extraction language
    // anchors chunk 1's recovered extraction and word generation even
    // though the retry was resumed after a restart.
    expect(
      generator.fixedLanguages.map((value) => value?.code),
      everyElement('en'),
    );
  });
  test('parallel pre-send failures each consume one retry', () async {
    final generator = _TestGenerator(
      generationFailures: {
        1: [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
        2: [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
    );

    final result =
        await const LearningGenerationChunkScheduler(maxConcurrency: 2).run(
          snapshot: _snapshot(total: 3, retryPolicy: fastRetry),
          generator: generator,
          store: _MemoryTaskStore(),
          control: LearningGenerationTaskControl(),
          onProgress: (_) {},
          cancelToken: CancelToken(),
        );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.generateWordCalls, 5);
    expect(
      result
          .chunkCheckpoints[1]
          .wordStates
          .single
          .componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
      1,
    );
    expect(
      result
          .chunkCheckpoints[2]
          .wordStates
          .single
          .componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
      1,
    );
    expect(result.callCounts.countFor(GenerationCallCategory.networkRetry), 2);
  });

  test('runs first chunk before the parallel workers', () async {
    final generator = _TestGenerator(
      generateDelay: const Duration(milliseconds: 2),
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 7),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.started.first, 0);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(result.completedChunks, hasLength(7));
  });

  test('selected language is fixed for every chunk', () async {
    final generator = _TestGenerator();
    final snapshot = _snapshot(
      total: 3,
      language: const LearningLanguage(
        code: 'ja',
        name: '日语',
        nativeName: '日本語',
      ),
    );

    await scheduler.run(
      snapshot: snapshot,
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    // Two calls per chunk record a language: extraction and word generation.
    expect(generator.fixedLanguages, hasLength(6));
    expect(
      generator.fixedLanguages.map((value) => value?.code),
      everyElement('ja'),
    );
  });

  test(
    'never exceeds five active chunks and hard caps configuration',
    () async {
      final generator = _TestGenerator(
        generateDelay: const Duration(milliseconds: 8),
      );

      await const LearningGenerationChunkScheduler(maxConcurrency: 9).run(
        snapshot: _snapshot(total: 10),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(generator.maxActive, lessThanOrEqualTo(5));
      expect(generator.maxActive, 5);
    },
  );

  test('skips completed chunks and resumes running chunks', () async {
    final generator = _TestGenerator();
    final snapshot = _snapshot(
      total: 4,
      completedIndices: {0, 2},
      runningChunkIndices: {1},
    );

    final result = await scheduler.run(
      snapshot: snapshot,
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.started, isNot(contains(0)));
    expect(generator.started, contains(1));
    expect(generator.started, isNot(contains(2)));
    expect(result.completedChunks, hasLength(4));
  });

  test('stops scheduling after an unrecoverable failure', () async {
    final generator = _TestGenerator(
      generationFailures: {
        1: [LearningGenerationException(LearningGenerationFailureKind.server)],
      },
    );

    final result =
        await const LearningGenerationChunkScheduler(maxConcurrency: 1).run(
          snapshot: _snapshot(total: 5),
          generator: generator,
          store: _MemoryTaskStore(),
          control: LearningGenerationTaskControl(),
          onProgress: (_) {},
          cancelToken: CancelToken(),
        );

    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(result.failedChunkIndices, {1});
    expect(result.completedChunks.map((chunk) => chunk.index), [0]);
    expect(generator.started, [0, 1]);
  });

  test('progress additions round-trip through JSON', () {
    final retryAt = DateTime.utc(2026, 11, 2, 12, 0, 8);
    const progress = LearningGenerationTaskProgress(
      completedChunks: 2,
      totalChunks: 5,
      activeChunks: 1,
      stage: LearningGenerationStage.reviewing,
      currentChunkIndex: 3,
      retryingChunks: {3, 4},
      nextAutoRetryAt: null,
    );
    final withRetryAt = LearningGenerationTaskProgress(
      completedChunks: progress.completedChunks,
      totalChunks: progress.totalChunks,
      activeChunks: progress.activeChunks,
      stage: progress.stage,
      currentChunkIndex: progress.currentChunkIndex,
      retryingChunks: progress.retryingChunks,
      nextAutoRetryAt: retryAt,
    );

    final decoded = LearningGenerationTaskProgress.fromJson(
      withRetryAt.toJson(),
    );

    expect(decoded.currentChunkIndex, 3);
    expect(decoded.retryingChunks, {3, 4});
    expect(decoded.nextAutoRetryAt, retryAt);
  });

  test('cancelled scheduler returns cancelled state', () async {
    final token = CancelToken()..cancel();
    final generator = _TestGenerator();
    final result = await scheduler.run(
      snapshot: _snapshot(total: 3),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: token,
    );

    expect(result.phase, LearningGenerationTaskPhase.cancelled);
    expect(result.completedChunks, isEmpty);
    expect(generator.extractCalls, 0);
    expect(generator.generateWordCalls, 0);
  });

  test('extract then per-word generate and review run in order', () async {
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['alpha', 'beta']),
      },
      wordGenerationFailures: {
        'beta': [
          LearningGenerationException(LearningGenerationFailureKind.server),
        ],
      },
    );

    final paused = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    // The failure only interrupts word two; word one's checkpoint survives.
    expect(paused.phase, LearningGenerationTaskPhase.paused);
    expect(generator.callLog, [
      'extract 0',
      'generate 0:alpha',
      'review 0:alpha',
      'generate 0:beta',
    ]);
    final words = paused.chunkCheckpoints[0].wordStates;
    expect(words[0].reviewed, isNotNull);
    expect(words[1].reviewed, isNull);
    expect(paused.chunkCheckpoints[0].extraction, isNotNull);

    final resumeGenerator = _TestGenerator(
      extractions: {
        0: _extractionWith(['alpha', 'beta']),
      },
    );
    final resumed = await scheduler.run(
      snapshot: paused,
      generator: resumeGenerator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(resumeGenerator.extractCalls, 0);
    expect(resumeGenerator.callLog, ['generate 0:beta', 'review 0:beta']);
    expect(resumed.phase, LearningGenerationTaskPhase.awaitingMerge);
    final draft = resumed.chunkCheckpoints[0].reviewedDraft!;
    expect(draft.reviewed.words.map((word) => word.headword), [
      'alpha',
      'beta',
    ]);
    expect(draft.initial.words.map((word) => word.headword), ['alpha', 'beta']);
    // Per-stage attempts stay visible to the failure sheet: every component
    // call counts, including the failed beta core in the first run.
    final resumedCheckpoint = resumed.chunkCheckpoints[0];
    expect(resumedCheckpoint.generationAttempts, 5);
    expect(resumedCheckpoint.reviewAttempts, 2);
    expect(resumedCheckpoint.wordStates[0].attempts, 3);
    expect(resumedCheckpoint.wordStates[1].attempts, 4);
  });

  test('word totals exclude duplicated and deduped headwords', () async {
    // The extraction repeats its own headword (exact and normalized case),
    // which the dedup rules drop from wordStates.
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['word1', 'word1', 'Word1']),
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    // The total counts scheduled wordStates, not raw extraction words, so
    // duplicates cannot leave the run stuck below 100%.
    expect(result.chunkCheckpoints[0].wordStates, hasLength(1));
    expect(result.progress.totalWords, 1);
    expect(result.progress.completedWords, 1);
  });

  test(
    'cross-chunk dedup keeps word totals consistent with wordStates',
    () async {
      final generator = _TestGenerator(
        extractions: {
          1: _extractionWith(['word0', 'word1']),
        },
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 2, completedIndices: {0}),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      // Only chunk 1 extracts; it receives chunk 0's completed headwords.
      expect(generator.headwordsReceived.single, ['word0']);
      // 'word0' is deduped away, so only 'word1' is scheduled.
      expect(result.chunkCheckpoints[1].wordStates, hasLength(1));
      expect(result.progress.totalWords, 1);
      expect(result.progress.completedWords, 1);
    },
  );

  test(
    'scheduler-owned extraction repair counts use the extraction categories',
    () async {
      final generator = _TestGenerator(
        extractionLadder: {
          0: [
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.schemaInvalid,
            ),
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.schemaInvalid,
            ),
            _ExtractionAttempt(value: _defaultExtraction(0)),
          ],
        },
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(generator.extractCalls, 3);
      expect(result.callCounts.countFor(GenerationCallCategory.extraction), 2);
      expect(
        result.callCounts.countFor(GenerationCallCategory.extractionRepair),
        1,
      );
      expect(generator.extractionRepairCalls, 1);

      expect(
        result.callCounts.countFor(GenerationCallCategory.wordCoreFreshRetry),
        0,
      );
    },
  );

  test('component repair counts use the word generation categories', () async {
    final generator = _TestGenerator(
      coreFailures: [
        LearningGenerationFailureKind.invalidJson,
        LearningGenerationFailureKind.server,
      ],
    );

    final paused = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(paused.phase, LearningGenerationTaskPhase.paused);
    expect(
      generator.callCounts.countFor(GenerationCallCategory.wordGeneration),
      1,
    );
    expect(
      generator.callCounts.countFor(
        GenerationCallCategory.wordGenerationRepair,
      ),
      1,
    );
    expect(
      paused.chunkCheckpoints[0].wordStates.single.repairContexts,
      isNotEmpty,
    );

    // The resumed component repair path keeps wordGenerationRepair separate
    // from the first question-batch call.
    final resumeGenerator = _TestGenerator();
    final resumed = await scheduler.run(
      snapshot: paused,
      generator: resumeGenerator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(resumed.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(
      resumeGenerator.callCounts.countFor(
        GenerationCallCategory.wordGenerationRepair,
      ),
      1,
    );
    expect(
      resumeGenerator.callCounts.countFor(
        GenerationCallCategory.wordGeneration,
      ),
      1,
    );
  });

  test('progress reports word totals only after extraction lands', () async {
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['alpha', 'beta']),
      },
    );
    final progress = <LearningGenerationTaskProgress>[];

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: progress.add,
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    // Totals come from completed extractions; unextracted chunks stay out of
    // the denominator so progress never stalls below 100%.
    expect(result.progress.totalWords, 2);
    expect(result.progress.completedWords, 2);
    final completedSequence = [
      for (final value in progress) value.completedWords,
    ];
    expect(progress.map((value) => value.totalWords), contains(0));
    expect(completedSequence, contains(0));
    expect(completedSequence, isNot(contains(1)));
    expect(completedSequence, contains(2));
    expect(completedSequence.last, 2);
  });

  test('word network budget exhaustion pauses with the word failure', () async {
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['alpha', 'beta']),
      },
      wordGenerationFailures: {
        'beta': [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    // The first pre-send failure consumes beta's single auto retry; the
    // second one exhausts the budget and pauses the task.
    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(result.failedChunkIndices, {0});
    expect(generator.callLog, [
      'extract 0',
      'generate 0:alpha',
      'review 0:alpha',
      'generate 0:beta',
      'generate 0:beta',
    ]);
    final words = result.chunkCheckpoints[0].wordStates;
    // The completed word is untouched.
    expect(words[0].reviewed, isNotNull);
    expect(words[0].networkAutoRetriesUsed, 0);
    // The failed word keeps its typed failure and its consumed budget.
    expect(words[1].initial, isNull);
    expect(words[1].reviewed, isNull);
    expect(
      words[1].componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
      1,
    );
    expect(
      words[1].failure?.category,
      GenerationFailureCategory.networkBeforeSend,
    );
    expect(words[1].nextAutoRetryAt, isNull);
    expect(
      result.chunkCheckpoints[0].failure?.kind,
      LearningGenerationFailureKind.network,
    );
  });

  test('word network retry does not discard completed words', () async {
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['alpha', 'beta']),
      },
      wordGenerationFailures: {
        'beta': [
          LearningGenerationException(
            LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.callLog, [
      'extract 0',
      'generate 0:alpha',
      'review 0:alpha',
      'generate 0:beta',
      'generate 0:beta',
      'review 0:beta',
    ]);
    final words = result.chunkCheckpoints[0].wordStates;
    expect(words[0].reviewed, isNotNull);
    expect(words[0].networkAutoRetriesUsed, 0);
    expect(
      words[1].componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
      1,
    );
    expect(words[1].failure, isNull);
    expect(result.callCounts.countFor(GenerationCallCategory.networkRetry), 1);
  });

  test('extraction network retry re-runs only the extraction call', () async {
    final generator = _TestGenerator(
      extractionLadder: {
        0: [
          const _ExtractionAttempt(
            kind: LearningGenerationFailureKind.network,
            requestDefinitelyNotSent: true,
          ),
        ],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.extractCalls, 2);
    expect(generator.generateWordCalls, 1);
    expect(result.chunkCheckpoints[0].extractNetworkAutoRetriesUsed, 1);
    expect(result.chunkCheckpoints[0].extractAttempts, 2);
    expect(result.chunkCheckpoints[0].failure, isNull);
    expect(result.callCounts.countFor(GenerationCallCategory.networkRetry), 1);
  });

  test('resume skips extraction and completed words', () async {
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['alpha', 'beta']),
      },
    );
    final midState = _snapshot(
      total: 1,
      checkpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          extraction: _extractionWith(['alpha', 'beta']),
          wordStates: [
            GenerationWordCheckpoint(
              word: const ExtractedWord(headword: 'alpha'),
              initial: _word('alpha'),
              reviewed: _word('alpha'),
            ),
            const GenerationWordCheckpoint(
              word: ExtractedWord(headword: 'beta'),
            ),
          ],
        ),
      ],
    );

    final result = await scheduler.run(
      snapshot: midState,
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.extractCalls, 0);
    expect(generator.callLog, ['generate 0:beta', 'review 0:beta']);
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(
      result.chunkCheckpoints[0].reviewedDraft!.reviewed.words.map(
        (word) => word.headword,
      ),
      ['alpha', 'beta'],
    );
  });

  test('extraction with zero words pauses below the minimum gate', () async {
    final generator = _TestGenerator(extractions: {0: _extractionWith([])});

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(
      result.failureKind,
      LearningGenerationFailureKind.insufficientGeneratedWords,
    );
    expect(result.readyFileJson, isNull);
    expect(generator.extractCalls, 1);
    expect(generator.generateWordCalls, 0);
    expect(generator.reviewWordCalls, 0);
    final draft = result.chunkCheckpoints[0].reviewedDraft!;
    expect(draft.reviewed.words, isEmpty);
    expect(draft.initial.words, isEmpty);
    expect(result.completedChunks, hasLength(1));
  });

  test('dedup headwords are rebuilt from all completed chunks', () async {
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['run']),
        1: _extractionWith(['walk']),
        2: _extractionWith(['jump']),
      },
    );

    // Serial scheduling, so chunk 2 is extracted after chunks 0 and 1 both
    // completed and the dedup list contains both headwords.
    final result =
        await const LearningGenerationChunkScheduler(maxConcurrency: 1).run(
          snapshot: _snapshot(total: 3),
          generator: generator,
          store: _MemoryTaskStore(),
          control: LearningGenerationTaskControl(),
          onProgress: (_) {},
          cancelToken: CancelToken(),
        );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.headwordsReceived[0], isEmpty);
    // Completed chunks feed the dedup list: chunk 1 sees chunk 0's word and
    // chunk 2 sees both completed chunks' words.
    expect(generator.headwordsReceived[1], ['run']);
    expect(generator.headwordsReceived[2], ['run', 'walk']);
  });

  test('first chunk completes before any other chunk starts', () async {
    final generator = _TestGenerator(
      extractions: {
        0: _extractionWith(['a0']),
        1: _extractionWith(['a1']),
        2: _extractionWith(['a2']),
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 3),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    final firstOtherCall = generator.callLog.indexWhere(
      (entry) =>
          !entry.startsWith('extract 0') &&
          !entry.startsWith('generate 0') &&
          !entry.startsWith('review 0'),
    );
    final firstChunkReview = generator.callLog.indexOf('review 0:a0');
    expect(firstChunkReview, isNot(-1));
    expect(firstOtherCall, isNot(-1));
    expect(firstChunkReview, lessThan(firstOtherCall));

    // The user language was unset, so chunk 0's extraction language anchors
    // every later call.
    expect(
      generator.fixedLanguages.take(2).map((value) => value?.code),
      everyElement(isNull),
    );
    expect(
      generator.fixedLanguages.skip(2).map((value) => value?.code),
      everyElement('en'),
    );
  });

  test(
    'core repair and fresh retry recover without skipping the word',
    () async {
      final generator = _TestGenerator(
        coreFailures: const [
          LearningGenerationFailureKind.invalidJson,
          LearningGenerationFailureKind.schemaInvalid,
        ],
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.skippedWords, isEmpty);
      expect(result.completedChunks.single.draft.reviewed.words, hasLength(1));
      expect(generator.coreAttempts, 3);
      expect(generator.coreRepairCalls, 1);
    },
  );

  test('successful targeted repair increments only repair recovery', () async {
    final generator = _TestGenerator(
      coreFailures: const [LearningGenerationFailureKind.invalidJson],
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.skippedWords, isEmpty);
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordCoreRepair),
      1,
    );
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordCoreFreshRetry),
      0,
    );
    expect(result.repairRecoveredCount, 1);
    expect(result.freshRetryRecoveredCount, 0);
  });

  test(
    'component call sites record exact first repair and fresh categories',
    () async {
      final generator = _TestGenerator(
        coreFailures: const [
          LearningGenerationFailureKind.invalidJson,
          LearningGenerationFailureKind.schemaInvalid,
        ],
        emitCompatibilityFallback: true,
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.callCounts.countFor(GenerationCallCategory.wordCore), 1);
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordCoreRepair),
        1,
      );
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordCoreFreshRetry),
        1,
      );
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordQuestions),
        1,
      );
      expect(result.callCounts.countFor(GenerationCallCategory.wordReview), 1);
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordGeneration),
        0,
      );
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordGenerationRepair),
        0,
      );
      expect(
        result.callCounts.countFor(GenerationCallCategory.manualWordReview),
        0,
      );
      expect(
        result.callCounts.countFor(
          GenerationCallCategory.compatibilityFallback,
        ),
        greaterThan(0),
      );
      expect(result.repairRecoveredCount, 0);
      expect(result.freshRetryRecoveredCount, 1);
      expect(result.outputTruncatedCount, 0);
    },
  );

  test(
    'question repair and fresh retry use exact component categories',
    () async {
      final generator = _TestGenerator(
        questionFailures: const [
          LearningGenerationFailureKind.invalidJson,
          LearningGenerationFailureKind.schemaInvalid,
        ],
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.skippedWords, isEmpty);
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordQuestions),
        1,
      );
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordQuestionsRepair),
        1,
      );
      expect(
        result.callCounts.countFor(
          GenerationCallCategory.wordQuestionsFreshRetry,
        ),
        1,
      );
      expect(result.repairRecoveredCount, 0);
      expect(result.freshRetryRecoveredCount, 1);
    },
  );

  test(
    'review-driven correction is counted separately from recovery',
    () async {
      final generator = _TestGenerator()
        ..reviewVerdict = WordReviewVerdict.fixable
        ..coreDefinitions = ['old definition', 'corrected definition'];

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.callCounts.countFor(GenerationCallCategory.wordReview), 2);
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordReviewCorrection),
        1,
      );
      expect(result.repairRecoveredCount, 0);
      expect(result.freshRetryRecoveredCount, 0);
    },
  );

  test('valid second fixable review is not counted as unavailable', () async {
    final generator = _TestGenerator()
      ..reviewVerdict = WordReviewVerdict.fixable
      ..coreDefinitions = ['old definition', 'corrected definition'];

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    final word = result.chunkCheckpoints.single.wordStates.single;
    expect(word.status, GenerationWordStatus.completed);
    expect(word.reviewUnavailable, isFalse);
    expect(result.callCounts.countFor(GenerationCallCategory.wordReview), 2);
  });

  test('core correction pre-send retry charges the core component', () async {
    final network = LearningGenerationException(
      LearningGenerationFailureKind.network,
      requestDefinitelyNotSent: true,
    );
    final generator = _TestGenerator(
      coreScriptedFailures: [null, network, null],
    )..reviewVerdict = WordReviewVerdict.fixable;

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    final word = result.chunkCheckpoints.single.wordStates.single;
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(
      word.componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
      1,
    );
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordReviewCorrection),
      2,
    );
    expect(result.callCounts.countFor(GenerationCallCategory.networkRetry), 1);
  });

  test(
    'question correction pre-send retry charges the questions component',
    () async {
      final network = LearningGenerationException(
        LearningGenerationFailureKind.network,
        requestDefinitelyNotSent: true,
      );
      final generator =
          _TestGenerator(questionScriptedFailures: [null, network, null])
            ..reviewVerdict = WordReviewVerdict.fixable
            ..reviewFindings = const [
              WordReviewFinding(code: WordReviewFindingCode.answerMismatch),
            ];

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      final word = result.chunkCheckpoints.single.wordStates.single;
      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(
        word.componentNetworkAutoRetriesUsed[WordGenerationComponent.questions],
        1,
      );
      expect(
        result.callCounts.countFor(GenerationCallCategory.wordReviewCorrection),
        2,
      );
      expect(
        result.callCounts.countFor(GenerationCallCategory.networkRetry),
        1,
      );
    },
  );

  test('exhausted recovery attempts do not count as recoveries', () async {
    final generator = _TestGenerator()..alwaysFailCoreFor = 'alpha';

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, extractedWords: ['alpha', 'beta']),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.skippedWords.single.headword, 'alpha');
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordCoreRepair),
      1,
    );
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordCoreFreshRetry),
      1,
    );
    expect(result.repairRecoveredCount, 0);
    expect(result.freshRetryRecoveredCount, 0);
  });

  test('question-only review finding does not regenerate the core', () async {
    final generator = _TestGenerator()
      ..reviewVerdict = WordReviewVerdict.fixable
      ..reviewFindings = const [
        WordReviewFinding(
          code: WordReviewFindingCode.questionCoverage,
          formKey: 'base',
        ),
      ];

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.coreAttempts, 1);
    expect(generator.questionAttempts, 2);
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordReviewCorrection),
      1,
    );
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordCoreRepair),
      0,
    );
    expect(
      result.callCounts.countFor(GenerationCallCategory.wordCoreFreshRetry),
      0,
    );
  });

  test(
    'resumed snapshot keeps diagnostic counters until repair succeeds',
    () async {
      const repair = WordComponentRepair(
        component: WordGenerationComponent.core,
        invalidRawText: 'not json',
      );
      final initial = _snapshot(
        total: 1,
        checkpoints: [
          GenerationChunkCheckpoint(
            index: 0,
            extraction: _extractionWith(['word0']),
            wordStates: [
              const GenerationWordCheckpoint(
                word: ExtractedWord(headword: 'word0'),
                repairContexts: [repair],
              ),
            ],
          ),
        ],
        outputTruncatedCount: 1,
        freshRetryRecoveredCount: 3,
      );

      final paused = await scheduler.run(
        snapshot: initial,
        generator: _TestGenerator(
          coreFailures: [LearningGenerationFailureKind.server],
        ),
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(paused.phase, LearningGenerationTaskPhase.paused);
      expect(paused.repairRecoveredCount, 0);

      final resumed = await scheduler.run(
        snapshot: LearningGenerationTaskSnapshot.fromJson(paused.toJson()),
        generator: _TestGenerator(),
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(resumed.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(resumed.outputTruncatedCount, 1);
      expect(resumed.repairRecoveredCount, 1);
      expect(resumed.freshRetryRecoveredCount, 3);
    },
  );

  test(
    'exhausted core recovery skips one word and continues the chunk',
    () async {
      final generator = _TestGenerator()..alwaysFailCoreFor = 'alpha';

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1, extractedWords: ['alpha', 'beta']),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.skippedWords.single.headword, 'alpha');
      expect(
        result.completedChunks.single.draft.reviewed.words.single.headword,
        'beta',
      );
      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    },
  );

  test('all skipped words pause below the minimum gate', () async {
    final generator = _TestGenerator()..alwaysFailCoreFor = 'alpha';

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1, extractedWords: ['alpha']),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.skippedWords.single.headword, 'alpha');
    expect(result.skippedChunks.single.chunkIndex, 0);
    expect(result.skippedChunks.single.reason, 'coreInvalid');
    expect(result.completedChunks.single.draft.reviewed.words, isEmpty);
    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(
      result.failureKind,
      LearningGenerationFailureKind.insufficientGeneratedWords,
    );
    expect(result.readyFileJson, isNull);
  });

  test(
    'one skipped word still completes when half the words are generated',
    () async {
      final generator = _TestGenerator()..alwaysFailCoreFor = 'alpha';
      final cancelToken = CancelToken();

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1, extractedWords: ['alpha', 'beta']),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: cancelToken,
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(result.skippedWords, hasLength(1));
      expect(result.progress.completedWords, 1);
      expect(result.progress.totalWords, 2);
    },
  );

  test('below half the scheduled words pauses without a sparse pack', () async {
    final generator = _TestGenerator()
      ..alwaysFailCoreWords = {'alpha', 'beta', 'gamma'};
    final cancelToken = CancelToken();

    final result = await scheduler.run(
      snapshot: _snapshot(
        total: 1,
        extractedWords: ['alpha', 'beta', 'gamma', 'delta'],
      ),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: cancelToken,
    );

    expect(result.phase, LearningGenerationTaskPhase.paused);
    expect(
      result.failureKind,
      LearningGenerationFailureKind.insufficientGeneratedWords,
    );
    expect(result.readyFileJson, isNull);
    expect(result.skippedWords, hasLength(3));
    expect(result.progress.completedWords, 1);
    expect(result.progress.totalWords, 4);
  });

  test(
    'decoded legacy completed-only snapshot bypasses the sparse gate',
    () async {
      const readyFile = '{"retained":"ready"}';
      final legacyJson = _snapshot(total: 1).toJson();
      legacyJson.remove('chunkCheckpoints');
      legacyJson.remove('schemaVersion');
      legacyJson['phase'] = LearningGenerationTaskPhase.running.name;
      legacyJson['completedChunks'] = [
        CompletedLearningChunk(index: 0, draft: _reviewed(0)).toJson(),
      ];
      legacyJson['progress'] = <String, Object?>{
        ...(legacyJson['progress'] as Map).cast<String, Object?>(),
        'completedChunks': 1,
        'completedWords': 0,
        'totalWords': 0,
      };
      legacyJson['readyFileJson'] = readyFile;
      final decoded = LearningGenerationTaskSnapshot.fromJson(legacyJson);
      final generator = _TestGenerator();
      final cancelToken = CancelToken();

      final result = await scheduler.run(
        snapshot: decoded,
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: cancelToken,
      );

      expect(decoded.chunkCheckpoints.single.wordStates, hasLength(1));
      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(result.failureKind, isNull);
      expect(result.readyFileJson, readyFile);
      expect(result.progress.completedWords, 1);
      expect(result.progress.totalWords, 1);
      expect(generator.extractCalls, 0);
      expect(generator.generateWordCalls, 0);
    },
  );

  test(
    'partial question output keeps valid questions and requests only gaps',
    () async {
      final core = _coreWithForms('word0');
      final generator = _TestGenerator()
        ..questionBatches = [
          QuestionBatchDecodeResult(
            questions: [
              ChunkQuestionDraft(
                type: LearningQuestionType.fillBlank,
                stem: 'Use ___ for word0.',
                answers: ['word0'],
                formKey: 'base',
              ),
            ],
            rejected: const [],
          ),
          _questionsFor(core, formKeys: const {'base', 'past'}),
        ];

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(generator.recordedQuestionBatches.first.questions, hasLength(1));
      expect(
        generator.targetFormKeysCalls.map(
          (keys) => keys.toList(growable: false)..sort(),
        ),
        [<String>[], <String>[]],
      );
      expect(result.skippedWords, isEmpty);
    },
  );

  test('structured mode cache survives task persistence', () async {
    final generator = _TestGenerator()..rememberCoreToolCall = true;

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(
      result.structuredOutputModes['learning_word_core'],
      StructuredOutputMode.toolCall,
    );
  });

  test('truncated output skips repair and starts a clean retry', () async {
    final generator = _TestGenerator()
      ..coreFinishReasons = [
        StructuredLlmFinishReason.length,
        StructuredLlmFinishReason.stop,
      ];

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.coreRepairCalls, 0);
    expect(generator.coreAttempts, 2);
    expect(result.skippedWords, isEmpty);
    expect(result.outputTruncatedCount, 1);
    expect(result.repairRecoveredCount, 0);
    expect(result.freshRetryRecoveredCount, 1);
  });

  test('review correction preserves initial/reviewed diff metadata', () async {
    final generator = _TestGenerator()
      ..reviewVerdict = WordReviewVerdict.fixable
      ..coreDefinitions = ['old definition', 'corrected definition'];

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    final chunk = result.completedChunks.single.draft;
    expect(chunk.initial.words.single.definitions.first, 'old definition');
    expect(
      chunk.reviewed.words.single.definitions.first,
      'corrected definition',
    );
    expect(countReviewChangedWords([chunk]), 1);
  });

  test('review format failure keeps the assembled word', () async {
    final generator = _TestGenerator(
      reviewFailures: {
        0: [
          LearningGenerationException(
            LearningGenerationFailureKind.invalidJson,
          ),
        ],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    final word = result.chunkCheckpoints.single.wordStates.single;
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(result.skippedWords, isEmpty);
    expect(word.status, GenerationWordStatus.completed);
    expect(word.reviewed, isNotNull);
    expect(result.validationIssueCounts.total, 1);
  });

  test(
    'general question gap calls a full batch without a targeted repair',
    () async {
      final core = _coreWithForms('word0');
      final firstBatch = _questionsFor(core, includeGeneral: false);
      final generator = _TestGenerator(
        questionBatches: [
          QuestionBatchDecodeResult(
            questions: firstBatch.questions,
            rejected: const [
              LearningValidationError(
                path: 'questions[0]',
                message: 'unsupported question type',
              ),
            ],
          ),
          _questionsFor(core, includeGeneral: true),
        ],
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(generator.targetFormKeysCalls, hasLength(2));
      expect(generator.targetFormKeysCalls.first, isEmpty);
      expect(generator.targetFormKeysCalls.last, isEmpty);
      expect(generator.repairCalls, 0);
      expect(
        result.validationIssueCounts.countFor(
          ValidationIssueCategory.questionFormat,
        ),
        1,
      );
    },
  );

  test(
    'extraction recovers from a failed targeted repair with a clean call',
    () async {
      final generator = _TestGenerator(
        extractionLadder: {
          0: [
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.invalidJson,
            ),
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.schemaInvalid,
            ),
            _ExtractionAttempt(value: _defaultExtraction(0)),
          ],
        },
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(generator.extractionRepairCalls, 1);
      expect(generator.extractCalls, 3);
      expect(generator.extractionRepairFlags, [false, true, false]);
    },
  );

  test(
    'truncated extraction skips repair and starts clean regeneration',
    () async {
      final generator = _TestGenerator(
        extractionLadder: {
          0: [
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.invalidJson,
              finishReason: StructuredLlmFinishReason.length,
            ),
            _ExtractionAttempt(value: _defaultExtraction(0)),
          ],
        },
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(generator.extractionRepairCalls, 0);
      expect(generator.extractionFinishReasons, [
        StructuredLlmFinishReason.length,
        StructuredLlmFinishReason.stop,
      ]);
    },
  );

  test('exhausted extraction skips only that chunk and continues', () async {
    final generator = _TestGenerator(
      extractionLadder: {
        0: [
          const _ExtractionAttempt(
            kind: LearningGenerationFailureKind.invalidJson,
          ),
          const _ExtractionAttempt(
            kind: LearningGenerationFailureKind.invalidJson,
          ),
          const _ExtractionAttempt(
            kind: LearningGenerationFailureKind.schemaInvalid,
          ),
        ],
        1: [_ExtractionAttempt(value: _defaultExtraction(1))],
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 2),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(result.skippedChunks, hasLength(1));
    expect(result.skippedChunks.single.chunkIndex, 0);
    expect(
      result.chunkCheckpoints[1].wordStates.single.status,
      GenerationWordStatus.completed,
    );
  });

  test(
    'skipped first extraction does not anchor later chunks to English',
    () async {
      const sequential = LearningGenerationChunkScheduler(maxConcurrency: 1);
      WordExtraction frenchExtraction(int index) => WordExtraction(
        title: '测试',
        description: '测试描述',
        language: const LearningLanguage(code: 'fr', name: '法语'),
        words: [ExtractedWord(headword: 'word$index')],
      );
      final generator = _TestGenerator(
        extractionLadder: {
          0: [
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.invalidJson,
            ),
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.invalidJson,
            ),
            const _ExtractionAttempt(
              kind: LearningGenerationFailureKind.schemaInvalid,
            ),
          ],
        },
        extractions: {1: frenchExtraction(1), 2: frenchExtraction(2)},
      );

      final result = await sequential.run(
        snapshot: _snapshot(total: 3),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(result.language, isNull);
      expect(result.skippedChunks.single.chunkIndex, 0);
      expect(result.chunkCheckpoints[0].extraction!.language.code, isEmpty);
      expect(
        generator.fixedLanguages
            .where((value) => value != null)
            .map((value) => value!.code),
        everyElement('fr'),
      );
      expect(
        generator.fixedLanguages.map((value) => value?.code),
        isNot(contains('en')),
      );
    },
  );

  test('selected headword mismatch uses the normal repair ladder', () async {
    final generator = _TestGenerator(
      coreHeadwordOverrides: ['different-word', 'word0'],
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generator.coreAttempts, 2);
    expect(generator.coreRepairCalls, 1);
    expect(
      result.chunkCheckpoints.single.wordStates.single.reviewed?.headword,
      'word0',
    );
  });

  test('exhausted headword mismatch skips the word', () async {
    final generator = _TestGenerator(
      coreHeadwordOverrides: const ['wrong-one', 'wrong-two', 'wrong-three'],
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 1),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    expect(generator.coreAttempts, 3);
    expect(result.skippedWords.single.reason, WordSkipReason.coreInvalid);
    expect(result.phase, LearningGenerationTaskPhase.paused);
  });

  test(
    'core and questions each consume their own pre-send network retry',
    () async {
      final generator = _TestGenerator(
        generationFailures: {
          0: [
            LearningGenerationException(
              LearningGenerationFailureKind.network,
              requestDefinitelyNotSent: true,
            ),
          ],
        },
        questionNetworkFailures: {
          'word0': [
            LearningGenerationException(
              LearningGenerationFailureKind.network,
              requestDefinitelyNotSent: true,
            ),
          ],
        },
      );

      final result = await scheduler.run(
        snapshot: _snapshot(total: 1, retryPolicy: fastRetry),
        generator: generator,
        store: _MemoryTaskStore(),
        control: LearningGenerationTaskControl(),
        onProgress: (_) {},
        cancelToken: CancelToken(),
      );

      expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
      expect(
        result.callCounts.countFor(GenerationCallCategory.networkRetry),
        2,
      );
      expect(generator.coreAttempts, 2);
      expect(generator.questionAttempts, 2);
      final state = result.chunkCheckpoints.single.wordStates.single;
      expect(
        state.componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
        1,
      );
      expect(
        state.componentNetworkAutoRetriesUsed[WordGenerationComponent
            .questions],
        1,
      );
      expect(state.networkAutoRetriesUsed, 0);
    },
  );

  test('parallel chunks generate one normalized shared headword', () async {
    final generator = _TestGenerator(
      extractions: {
        1: _extractionWith(['shared', 'alpha']),
        2: _extractionWith(['SHARED ', 'beta']),
      },
    );

    final result = await scheduler.run(
      snapshot: _snapshot(total: 3, completedIndices: {0}),
      generator: generator,
      store: _MemoryTaskStore(),
      control: LearningGenerationTaskControl(),
      onProgress: (_) {},
      cancelToken: CancelToken(),
    );

    final generated = [
      for (final checkpoint in result.chunkCheckpoints)
        for (final word in checkpoint.wordStates)
          word.word.headword.trim().toLowerCase(),
    ];
    expect(result.phase, LearningGenerationTaskPhase.awaitingMerge);
    expect(generated.where((headword) => headword == 'shared'), hasLength(1));
    expect(generated, contains('alpha'));
    expect(generated, contains('beta'));
  });
}

Future<void> _waitUntil(bool Function() condition) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    if (condition()) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  fail('Condition was not reached in time.');
}

LearningGenerationTaskSnapshot _snapshot({
  required int total,
  Set<int> completedIndices = const {},
  Set<int> runningChunkIndices = const {},
  List<String>? extractedWords,
  LearningLanguage? language,
  GenerationRetryPolicy retryPolicy = const GenerationRetryPolicy(),
  List<GenerationChunkCheckpoint>? checkpoints,
  int outputTruncatedCount = 0,
  int repairRecoveredCount = 0,
  int freshRetryRecoveredCount = 0,
}) {
  final now = DateTime.utc(2026, 10, 28);
  final completed = <GenerationChunkCheckpoint>[
    for (final index in completedIndices)
      GenerationChunkCheckpoint(
        index: index,
        initialDraft: _draft(index),
        reviewedDraft: _reviewed(index),
      ),
  ];
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.test',
    packId: 'generated.test',
    phase: LearningGenerationTaskPhase.running,
    createdAt: now,
    updatedAt: now,
    exportedAt: now,
    language: language,
    retryPolicy: retryPolicy,
    outputTruncatedCount: outputTruncatedCount,
    repairRecoveredCount: repairRecoveredCount,
    freshRetryRecoveredCount: freshRetryRecoveredCount,
    model: LearningGenerationTaskModelSnapshot(
      profileId: 'profile-1',
      spaceId: SpaceId.guest(),
      displayName: '测试模型',
      protocol: LlmProtocol.openAiChatCompletions,
      baseUrl: 'http://127.0.0.1:8080',
      endpointPath: '/v1/chat/completions',
      modelId: 'test-model',
      createdAt: now,
      updatedAt: now,
    ),
    progress: LearningGenerationTaskProgress(
      completedChunks: completedIndices.length,
      totalChunks: total,
      activeChunks: 0,
      stage: LearningGenerationStage.generating,
    ),
    chunks: [
      for (var index = 0; index < total; index++)
        LearningMaterialChunk(index: index, text: 'chunk $index'),
    ],
    chunkCheckpoints:
        checkpoints ??
        (extractedWords == null
            ? completed
            : [
                GenerationChunkCheckpoint(
                  index: 0,
                  extraction: _extractionWith(extractedWords),
                  wordStates: [
                    for (final headword in extractedWords)
                      GenerationWordCheckpoint(
                        word: ExtractedWord(headword: headword),
                      ),
                  ],
                ),
              ]),
    runningChunkIndices: runningChunkIndices,
  );
}

Map<String, Object?> _firstWordJson(LearningGenerationTaskSnapshot snapshot) {
  final checkpoints = snapshot.toJson()['chunkCheckpoints']! as List;
  final checkpoint = checkpoints.first as Map;
  final wordStates = checkpoint['wordStates']! as List;
  return (wordStates.first as Map).cast<String, Object?>();
}

LearningGenerationTaskSnapshot _snapshotWithResumeCount(
  LearningGenerationTaskSnapshot snapshot, {
  required int wordIndex,
  required Map<String, int> counts,
}) {
  final json = snapshot.toJson();
  final checkpoints = json['chunkCheckpoints']! as List;
  final checkpoint = checkpoints.first as Map;
  final wordStates = checkpoint['wordStates']! as List;
  final word = wordStates[wordIndex] as Map;
  word['componentRepairResumeCounts'] = {
    for (final entry in counts.entries) entry.key: entry.value,
  };
  return LearningGenerationTaskSnapshot.fromJson(json);
}

ChunkDraft _draft(int index) {
  return ChunkDraft(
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
}

ReviewedChunkDraft _reviewed(int index) {
  final draft = _draft(index);
  return ReviewedChunkDraft(initial: draft, reviewed: draft);
}

/// Default extraction: one word per chunk, matching the legacy draft helper.
WordExtraction _defaultExtraction(int index) {
  return WordExtraction(
    title: '测试',
    description: '测试描述',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [ExtractedWord(headword: 'word$index')],
  );
}

/// Scripted extraction with explicit headwords for the two-stage tests.
WordExtraction _extractionWith(List<String> headwords) {
  return WordExtraction(
    title: '测试',
    description: '测试描述',
    language: const LearningLanguage(code: 'en', name: '英语'),
    words: [
      for (final headword in headwords) ExtractedWord(headword: headword),
    ],
  );
}

/// One learnable v3 word for scripted headwords.
ChunkWordDraft _word(String headword) {
  return ChunkWordDraft(
    headword: headword,
    definitions: ['释义$headword'],
    senseKey: headword,
    forms: [LearningForm(key: 'base', text: headword, label: '原形')],
    questions: [
      ChunkQuestionDraft(
        type: LearningQuestionType.choice,
        stem: '$headword 的意思？',
        options: ['释义$headword', '其他'],
        answers: ['释义$headword'],
      ),
      ChunkQuestionDraft(
        type: LearningQuestionType.fillBlank,
        stem: 'I ___ $headword.',
        answers: [headword],
        formKey: 'base',
      ),
      ChunkQuestionDraft(
        type: LearningQuestionType.dictation,
        stem: '听写 $headword。',
        answers: [headword],
        formKey: 'base',
      ),
    ],
  );
}

WordCoreDraft _coreWithForms(String headword, {List<String>? definitions}) {
  return WordCoreDraft(
    headword: headword,
    definitions: definitions ?? ['释义$headword'],
    examples: const [],
    senseKey: headword,
    baseForm: LearningForm(key: 'base', text: headword, label: '原形'),
    alternateForms: [
      LearningForm(key: 'past', text: '${headword}ed', label: '过去式'),
    ],
  );
}

ChunkQuestionDraft _generalQuestion(String headword, List<String> definitions) {
  return ChunkQuestionDraft(
    type: LearningQuestionType.choice,
    stem: '$headword 的意思？',
    options: [definitions.first, '无关', '错误', '另一个意思'],
    answers: [definitions.first],
    explanation: '语境释义。',
  );
}

QuestionBatchDecodeResult _questionsFor(
  WordCoreDraft core, {
  Set<String>? formKeys,
  bool includeGeneral = true,
}) {
  final forms = <LearningForm>[core.baseForm, ...core.alternateForms];
  final keys = formKeys ?? forms.map((form) => form.key).toSet();
  final questions = <ChunkQuestionDraft>[];
  for (final form in forms) {
    if (!keys.contains(form.key)) {
      continue;
    }
    questions.add(
      ChunkQuestionDraft(
        type: LearningQuestionType.fillBlank,
        stem: 'Use ___ with ${form.key}.',
        answers: [form.text],
        formKey: form.key,
      ),
    );
    questions.add(
      ChunkQuestionDraft(
        type: LearningQuestionType.fillBlank,
        stem: 'Complete ___ as ${form.text}.',
        answers: [form.text],
        formKey: form.key,
      ),
    );
  }
  if (includeGeneral) {
    questions.add(_generalQuestion(core.headword, core.definitions));
  }
  return QuestionBatchDecodeResult(questions: questions, rejected: const []);
}

Map<String, Object?> _wordExtractionMap(WordExtraction extraction) {
  return <String, Object?>{
    'title': extraction.title,
    'description': extraction.description,
    'language': <String, Object?>{
      'code': extraction.language.code,
      'name': extraction.language.name,
      'nativeName': extraction.language.nativeName,
    },
    'words': [
      for (final word in extraction.words)
        <String, Object?>{
          'headword': word.headword,
          'senseHint': word.senseHint,
          'formHint': word.formHint,
        },
    ],
  };
}

class _ExtractionAttempt {
  const _ExtractionAttempt({
    this.value,
    this.kind,
    this.finishReason = StructuredLlmFinishReason.stop,
    this.requestDefinitelyNotSent = false,
  });

  final WordExtraction? value;
  final LearningGenerationFailureKind? kind;
  final StructuredLlmFinishReason finishReason;
  final bool requestDefinitelyNotSent;
}

class _TestGenerator implements ComponentChunkGenerator {
  _TestGenerator({
    Map<int, List<Exception>> extractFailures = const {},
    Map<int, WordExtraction> extractions = const {},
    Map<String, List<Exception>> wordGenerationFailures = const {},
    Map<int, List<Exception>> generationFailures = const {},
    Map<int, List<Exception>> reviewFailures = const {},
    Map<int, List<Exception>> repairFailures = const {},
    Map<int, Completer<void>> generateGates = const {},
    List<LearningGenerationFailureKind> coreFailures = const [],
    List<Object?> coreScriptedFailures = const [],
    List<StructuredLlmFinishReason> coreFinishReasons = const [],
    List<LearningGenerationFailureKind> questionFailures = const [],
    List<Object?> questionScriptedFailures = const [],
    Map<String, List<Exception>> questionNetworkFailures = const {},
    Map<int, List<_ExtractionAttempt>> extractionLadder = const {},
    List<String>? coreHeadwordOverrides,
    List<String>? coreDefinitions,
    List<QuestionBatchDecodeResult> questionBatches = const [],
    this.generateDelay = Duration.zero,
    this.emitCompatibilityFallback = false,
  }) : extractFailures = _queued(extractFailures),
       extractions = Map<int, WordExtraction>.of(extractions),
       wordGenerationFailures = _queuedWords(wordGenerationFailures),
       generationFailures = _queued(generationFailures),
       reviewFailures = _queued(reviewFailures),
       repairFailures = _queued(repairFailures),
       generateGates = Map<int, Completer<void>>.of(generateGates),
       coreFailures = List<LearningGenerationFailureKind>.of(coreFailures),
       coreScriptedFailures = List<Object?>.of(coreScriptedFailures),
       coreFinishReasons = List<StructuredLlmFinishReason>.of(
         coreFinishReasons,
       ),
       questionFailures = List<LearningGenerationFailureKind>.of(
         questionFailures,
       ),
       questionScriptedFailures = List<Object?>.of(questionScriptedFailures),
       questionNetworkFailures = _queuedWords(questionNetworkFailures),
       extractionLadder = {
         for (final entry in extractionLadder.entries)
           entry.key: List<_ExtractionAttempt>.of(entry.value),
       },
       coreHeadwordOverrides = coreHeadwordOverrides == null
           ? null
           : List<String>.of(coreHeadwordOverrides),
       coreDefinitions = coreDefinitions == null
           ? null
           : List<String>.of(coreDefinitions),
       questionBatches = List<QuestionBatchDecodeResult>.of(questionBatches);

  final Duration generateDelay;
  final bool emitCompatibilityFallback;
  ChunkRepairCheckpoint? generationRepairCheckpoint;

  /// Mirrors the real extraction repair flow: record a repair checkpoint and
  /// emit a second primary call for it before the extraction fails.
  final Map<int, List<Exception>> extractFailures;
  final Map<int, WordExtraction> extractions;

  /// Word-generation failures keyed by the headword being generated; checked
  /// before the chunk-level queue so a specific word can be targeted.
  final Map<String, List<Exception>> wordGenerationFailures;

  /// Word-generation failures queued per chunk in call order.
  final Map<int, List<Exception>> generationFailures;
  final Map<int, List<Exception>> reviewFailures;
  final Map<int, List<Exception>> repairFailures;
  final Map<int, Completer<void>> generateGates;
  final List<LearningGenerationFailureKind> coreFailures;
  final List<Object?> coreScriptedFailures;
  List<StructuredLlmFinishReason> coreFinishReasons;
  final List<LearningGenerationFailureKind> questionFailures;
  final List<Object?> questionScriptedFailures;
  final Map<String, List<Exception>> questionNetworkFailures;
  final Map<int, List<_ExtractionAttempt>> extractionLadder;
  List<String>? coreHeadwordOverrides;
  List<String>? coreDefinitions;
  List<QuestionBatchDecodeResult> questionBatches;
  WordReviewVerdict reviewVerdict = WordReviewVerdict.ok;
  List<WordReviewFinding>? reviewFindings;

  String? alwaysFailCoreFor;
  Set<String> alwaysFailCoreWords = const {};
  bool rememberCoreToolCall = false;

  final List<int> started = [];
  final List<String> callLog = [];
  final Map<int, List<DateTime>> generateStartedAt = {};
  final Map<int, List<DateTime>> generationFailureAt = {};
  final List<DateTime> reviewStartedAt = [];
  final List<LearningLanguage?> fixedLanguages = [];
  final List<List<String>> headwordsReceived = [];
  final List<ChunkRepairCheckpoint> repairs = [];
  final List<Set<String>> targetFormKeysCalls = [];
  final List<bool> extractionRepairFlags = [];
  final List<StructuredLlmFinishReason> extractionFinishReasons = [];
  final List<QuestionBatchDecodeResult> recordedQuestionBatches = [];
  final StructuredOutputModeCache _outputModes = StructuredOutputModeCache();

  @override
  StructuredOutputModeCache get outputModes => _outputModes;

  GenerationCallCounts _callCounts = const GenerationCallCounts();
  GenerationCallCounts get callCounts => _callCounts;

  int extractCalls = 0;
  int extractionRepairCalls = 0;
  int reviewWordCalls = 0;
  int repairCalls = 0;
  int coreAttempts = 0;
  int coreRepairCalls = 0;
  int questionAttempts = 0;
  int active = 0;
  int maxActive = 0;

  int get generateWordCalls => coreAttempts;

  static Map<int, List<Exception>> _queued(Map<int, List<Exception>> source) =>
      {
        for (final entry in source.entries)
          entry.key: List<Exception>.of(entry.value),
      };

  static Map<String, List<Exception>> _queuedWords(
    Map<String, List<Exception>> source,
  ) => {
    for (final entry in source.entries)
      entry.key: List<Exception>.of(entry.value),
  };

  @override
  Future<WordExtraction> extractWords({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    if (extractionLadder.containsKey(chunk.index)) {
      throw StateError(
        'The decomposed scheduler must use extractWordsOnce for scripted extraction.',
      );
    }
    extractCalls++;
    callLog.add('extract ${chunk.index}');
    fixedLanguages.add(fixedLanguage);
    headwordsReceived.add(List<String>.of(generatedHeadwords));
    onStage?.call(LearningGenerationStage.extracting);
    _emitCalls(
      onCall,
      primary: GenerationCallCategory.extraction,
      repair: GenerationCallCategory.extractionRepair,
    );
    final failure = _pop(extractFailures, chunk.index);
    if (failure != null) {
      throw failure;
    }
    return extractions[chunk.index] ?? _defaultExtraction(chunk.index);
  }

  /// One-call extraction used by the decomposed recovery ladder.
  @override
  Future<WordExtraction> extractWordsOnce({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    WordComponentRepair? repair,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    extractCalls++;
    extractionRepairFlags.add(repair != null);
    extractionFinishReasons.add(StructuredLlmFinishReason.stop);
    if (repair != null) {
      extractionRepairCalls++;
    }
    callLog.add(
      repair == null
          ? 'extract ${chunk.index}'
          : 'extract repair ${chunk.index}',
    );
    fixedLanguages.add(fixedLanguage);
    headwordsReceived.add(List<String>.of(generatedHeadwords));
    onCall?.call(StructuredLlmCallKind.primary);
    if (emitCompatibilityFallback) {
      onCall?.call(StructuredLlmCallKind.jsonOnlyFallback);
    }
    final queued = extractionLadder[chunk.index];
    if (queued == null || queued.isEmpty) {
      final extraction =
          extractions[chunk.index] ?? _defaultExtraction(chunk.index);
      onResult?.call(
        StructuredLlmResult(
          value: _wordExtractionMap(extraction),
          rawText: '{"words":[]}',
        ),
      );
      return extraction;
    }
    final attempt = queued.removeAt(0);
    extractionFinishReasons[extractionFinishReasons.length - 1] =
        attempt.finishReason;
    onResult?.call(
      StructuredLlmResult(
        value: attempt.value == null
            ? const {'words': <Object?>[]}
            : _wordExtractionMap(attempt.value!),
        rawText: attempt.value == null ? '{"words":' : '{"words":[]}',
        finishReason: attempt.finishReason,
      ),
    );
    final kind = attempt.kind;
    if (kind != null) {
      throw LearningGenerationException(
        kind,
        requestDefinitelyNotSent: attempt.requestDefinitelyNotSent,
        issues: const [
          LearningValidationError(
            path: 'words',
            message: 'Invalid extraction.',
          ),
        ],
      );
    }
    return attempt.value ?? _defaultExtraction(chunk.index);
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
    coreAttempts++;
    if (repair != null) {
      coreRepairCalls++;
      repairCalls++;
    }
    started.add(chunk.index);
    callLog.add('generate ${chunk.index}:${word.headword}');
    generateStartedAt.putIfAbsent(chunk.index, () => []).add(DateTime.now());
    fixedLanguages.add(fixedLanguage);
    active++;
    if (active > maxActive) {
      maxActive = active;
    }
    _emitCalls(
      onCall,
      primary: repair == null
          ? GenerationCallCategory.wordGeneration
          : GenerationCallCategory.wordGenerationRepair,
    );
    try {
      final gate = generateGates[chunk.index];
      if (gate != null) {
        await gate.future;
      }
      if (generateDelay > Duration.zero) {
        await Future<void>.delayed(generateDelay);
      }
      final finishReason = coreFinishReasons.isEmpty
          ? StructuredLlmFinishReason.stop
          : coreFinishReasons.removeAt(0);
      final overriddenHeadword = coreHeadwordOverrides?.isEmpty ?? true
          ? null
          : coreHeadwordOverrides!.removeAt(0);
      final core = _coreWithForms(
        overriddenHeadword ?? word.headword,
        definitions: [_nextCoreDefinition(word.headword)],
      );
      onResult?.call(
        StructuredLlmResult(
          value: {'headword': core.headword},
          rawText: '{"headword":"${core.headword}"}',
          finishReason: finishReason,
        ),
      );
      if (rememberCoreToolCall) {
        _outputModes.remember(
          'learning_word_core',
          StructuredOutputMode.toolCall,
        );
      }
      final failure =
          _popWords(wordGenerationFailures, word.headword) ??
          _pop(generationFailures, chunk.index) ??
          _nextCoreFailure(word.headword, finishReason) ??
          _nextScriptedFailure(coreScriptedFailures);
      if (failure != null) {
        generationFailureAt
            .putIfAbsent(chunk.index, () => [])
            .add(DateTime.now());
        throw failure;
      }
      return core;
    } finally {
      active--;
    }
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
    questionAttempts++;
    if (repair != null) {
      repairCalls++;
    }
    targetFormKeysCalls.add(Set<String>.of(targetFormKeys));
    _emitCalls(
      onCall,
      primary: repair == null
          ? GenerationCallCategory.wordGeneration
          : GenerationCallCategory.wordGenerationRepair,
    );
    final networkFailure = _popWords(questionNetworkFailures, core.headword);
    if (networkFailure != null) {
      throw networkFailure;
    }
    if (questionFailures.isNotEmpty) {
      onResult?.call(
        const StructuredLlmResult(
          value: {'questions': 0},
          rawText: '{"questions":[]}',
          finishReason: StructuredLlmFinishReason.stop,
        ),
      );
      throw LearningGenerationException(
        questionFailures.removeAt(0),
        issues: const [
          LearningValidationError(path: 'questions', message: 'Invalid batch.'),
        ],
      );
    }
    final scriptedFailure = _nextScriptedFailure(questionScriptedFailures);
    if (scriptedFailure != null) {
      throw scriptedFailure;
    }
    final batch = questionBatches.isEmpty
        ? _questionsFor(
            core,
            formKeys: targetFormKeys.isEmpty ? null : targetFormKeys,
          )
        : questionBatches.removeAt(0);
    recordedQuestionBatches.add(batch);
    onResult?.call(
      StructuredLlmResult(
        value: {'questions': batch.questions.length},
        rawText: '{"questions":[]}',
        finishReason: StructuredLlmFinishReason.stop,
      ),
    );
    return batch;
  }

  @override
  Future<WordReviewResult> reviewAssembledWord({
    required LearningMaterialChunk chunk,
    required ChunkWordDraft word,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    void Function(StructuredLlmResult result)? onResult,
  }) async {
    reviewWordCalls++;
    callLog.add('review ${chunk.index}:${word.headword}');
    reviewStartedAt.add(DateTime.now());
    _emitCalls(
      onCall,
      primary: GenerationCallCategory.manualWordReview,
      repair: GenerationCallCategory.reviewRepair,
    );
    onResult?.call(
      const StructuredLlmResult(
        value: {'verdict': 'ok'},
        rawText: '{"verdict":"ok","findings":[]}',
      ),
    );
    final failure = _pop(reviewFailures, chunk.index);
    if (failure != null) {
      throw failure;
    }
    return WordReviewResult(
      verdict: reviewVerdict,
      findings:
          reviewFindings ??
          (reviewVerdict == WordReviewVerdict.fixable
              ? const [
                  WordReviewFinding(
                    code: WordReviewFindingCode.meaningMismatch,
                  ),
                ]
              : const []),
    );
  }

  @override
  Future<ChunkWordDraft> generateWordDraft({
    required LearningMaterialChunk chunk,
    required ExtractedWord word,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    coreAttempts++;
    started.add(chunk.index);
    callLog.add('generate ${chunk.index}:${word.headword}');
    generateStartedAt.putIfAbsent(chunk.index, () => []).add(DateTime.now());
    fixedLanguages.add(fixedLanguage);
    active++;
    if (active > maxActive) {
      maxActive = active;
    }
    onStage?.call(LearningGenerationStage.generating);
    final countedCalls = _emitCalls(
      onCall,
      primary: GenerationCallCategory.wordGeneration,
      repair: GenerationCallCategory.wordGenerationRepair,
    );
    try {
      final gate = generateGates[chunk.index];
      if (gate != null) {
        await gate.future;
      }
      if (generateDelay > Duration.zero) {
        await Future<void>.delayed(generateDelay);
      }
      final failure =
          _popWords(wordGenerationFailures, word.headword) ??
          _pop(generationFailures, chunk.index);
      if (failure != null) {
        generationFailureAt
            .putIfAbsent(chunk.index, () => [])
            .add(DateTime.now());
        if (generationRepairCheckpoint != null) {
          onRepairCheckpoint?.call(generationRepairCheckpoint!);
          countedCalls?.call(StructuredLlmCallKind.primary);
        }
        throw failure;
      }
      return _word(word.headword);
    } finally {
      active--;
    }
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
    reviewWordCalls++;
    callLog.add('review ${chunk.index}:${word.headword}');
    reviewStartedAt.add(DateTime.now());
    onStage?.call(LearningGenerationStage.reviewing);
    _emitCalls(
      onCall,
      primary: GenerationCallCategory.manualWordReview,
      repair: GenerationCallCategory.reviewRepair,
    );
    final failure = _pop(reviewFailures, chunk.index);
    if (failure != null) {
      throw failure;
    }
    return word;
  }

  @override
  Future<ChunkDraft> repairDraft({
    required LearningMaterialChunk chunk,
    required ChunkRepairCheckpoint repair,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    repairCalls++;
    callLog.add('repair ${chunk.index}');
    repairs.add(repair);
    onStage?.call(LearningGenerationStage.repairing);
    _emitCalls(
      onCall,
      primary: repair.target == ChunkRepairTarget.wordReview
          ? GenerationCallCategory.reviewRepair
          : GenerationCallCategory.wordGenerationRepair,
    );
    final failure = _pop(repairFailures, chunk.index);
    if (failure != null) {
      throw failure;
    }
    return _draft(chunk.index);
  }

  // Legacy one-call flow; the two-stage scheduler no longer routes through it.
  @override
  Future<ChunkDraft> generateDraft({
    required LearningMaterialChunk chunk,
    LearningLanguage? fixedLanguage,
    List<String> generatedHeadwords = const [],
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    onStage?.call(LearningGenerationStage.generating);
    _emitCalls(
      onCall,
      primary: GenerationCallCategory.generation,
      repair: GenerationCallCategory.generationRepair,
    );
    return _draft(chunk.index);
  }

  @override
  Future<ReviewedChunkDraft> reviewDraft({
    required LearningMaterialChunk chunk,
    required ChunkDraft initial,
    LearningLanguage? fixedLanguage,
    CancelToken? cancelToken,
    void Function(LearningGenerationStage stage)? onStage,
    StructuredLlmCallObserver? onCall,
    void Function(ChunkRepairCheckpoint repair)? onRepairCheckpoint,
  }) async {
    onStage?.call(LearningGenerationStage.reviewing);
    _emitCalls(
      onCall,
      primary: GenerationCallCategory.review,
      repair: GenerationCallCategory.reviewRepair,
    );
    return ReviewedChunkDraft(initial: initial, reviewed: _draft(chunk.index));
  }

  String _nextCoreDefinition(String headword) {
    final definitions = coreDefinitions;
    if (definitions != null && definitions.isNotEmpty) {
      return definitions.removeAt(0);
    }
    return '释义$headword';
  }

  Exception? _nextCoreFailure(
    String headword,
    StructuredLlmFinishReason finishReason,
  ) {
    if (alwaysFailCoreFor == headword ||
        alwaysFailCoreWords.contains(headword)) {
      return LearningGenerationException(
        LearningGenerationFailureKind.invalidJson,
        issues: const [
          LearningValidationError(path: 'core', message: 'Invalid word core.'),
        ],
      );
    }
    if (coreFailures.isNotEmpty) {
      return LearningGenerationException(
        coreFailures.removeAt(0),
        issues: const [
          LearningValidationError(path: 'core', message: 'Invalid word core.'),
        ],
      );
    }
    if (finishReason == StructuredLlmFinishReason.length) {
      return LearningGenerationException(
        LearningGenerationFailureKind.invalidJson,
        issues: const [
          LearningValidationError(path: 'core', message: 'Invalid word core.'),
        ],
      );
    }
    return null;
  }

  StructuredLlmCallObserver? _emitCalls(
    StructuredLlmCallObserver? onCall, {
    required GenerationCallCategory primary,
    GenerationCallCategory? repair,
  }) {
    StructuredLlmCallObserver? counted = onCall;
    if (counted != null) {
      final forwarded = counted;
      var primaryCalls = 0;
      counted = (kind) {
        if (kind == StructuredLlmCallKind.jsonOnlyFallback) {
          _callCounts = _callCounts.increment(
            GenerationCallCategory.compatibilityFallback,
          );
        } else {
          primaryCalls++;
          _callCounts = _callCounts.increment(
            primaryCalls == 1 ? primary : (repair ?? primary),
          );
        }
        forwarded(kind);
      };
    }
    counted?.call(StructuredLlmCallKind.primary);
    if (emitCompatibilityFallback) {
      counted?.call(StructuredLlmCallKind.jsonOnlyFallback);
    }
    return counted;
  }

  static Exception? _pop(Map<int, List<Exception>> failures, int index) {
    final values = failures[index];
    if (values == null || values.isEmpty) {
      return null;
    }
    return values.removeAt(0);
  }

  static Object? _nextScriptedFailure(List<Object?> failures) {
    if (failures.isEmpty) {
      return null;
    }
    return failures.removeAt(0);
  }

  static Exception? _popWords(
    Map<String, List<Exception>> failures,
    String key,
  ) {
    final values = failures[key];
    if (values == null || values.isEmpty) {
      return null;
    }
    return values.removeAt(0);
  }
}

class _MemoryTaskStore implements LearningGenerationTaskStore {
  LearningGenerationTaskSnapshot? snapshot;
  ExpiredGenerationNotice? expiredNotice;
  final List<LearningGenerationTaskSnapshot> writes = [];
  final Map<String, Uint8List> source = {};

  @override
  Future<void> delete() async {
    snapshot = null;
    source.clear();
  }

  @override
  Future<LearningGenerationTaskSnapshot?> readSnapshot() async => snapshot;

  @override
  Future<Uint8List?> readSourceBytes(String taskId) async => source[taskId];

  @override
  Future<void> writeSnapshot(LearningGenerationTaskSnapshot snapshot) async {
    this.snapshot = snapshot;
    writes.add(snapshot);
  }

  @override
  Future<void> writeSourceBytes(String taskId, Uint8List bytes) async {
    source[taskId] = bytes;
  }

  @override
  Future<void> deleteSourceBytes(String taskId) async {
    source.remove(taskId);
  }

  @override
  Future<ExpiredGenerationNotice?> readExpiredNotice() async => expiredNotice;

  @override
  Future<void> writeExpiredNotice(ExpiredGenerationNotice notice) async {
    expiredNotice = notice;
  }

  @override
  Future<void> clearExpiredNotice() async {
    expiredNotice = null;
  }
}
