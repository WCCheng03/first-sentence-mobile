import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/background/learning_generation_task_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_retry_policy.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generated_pack_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_chunker.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_material_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/reviewed_chunk_draft.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_learning/data/learning_library_repository.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  test('task snapshot round-trips completed and running chunks', () {
    final snapshot = testTaskSnapshot(
      completedChunk: reviewedChunk(index: 0),
      runningChunkIndices: {1},
      failedChunkIndices: {2},
    );

    final decoded = LearningGenerationTaskSnapshot.fromJson(snapshot.toJson());

    expect(decoded.taskId, snapshot.taskId);
    expect(decoded.packId, snapshot.packId);
    expect(decoded.exportedAt, snapshot.exportedAt);
    expect(decoded.completedChunks.single.index, 0);
    expect(decoded.runningChunkIndices, {1});
    expect(decoded.failedChunkIndices, {2});
    expect(decoded.progress.activeChunks, 2);
    expect(decoded.model.toProfile().modelId, 'test-model');
    expect(decoded.language?.code, 'en');
    expect(decoded.language?.name, '英语');
    expect(decoded.conflictChoices['pack.one'], PackConflictChoice.replace);
  });

  test('progress word fields default to zero for old snapshots', () {
    final decoded = LearningGenerationTaskProgress.fromJson(<String, Object?>{
      'completedChunks': 1,
      'totalChunks': 2,
      'activeChunks': 1,
      'stage': LearningGenerationStage.generating.name,
    });

    expect(decoded.completedWords, 0);
    expect(decoded.totalWords, 0);
  });

  test('progress word fields round-trip through JSON', () {
    const progress = LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 2,
      activeChunks: 1,
      stage: LearningGenerationStage.generating,
      completedWords: 3,
      totalWords: 20,
    );

    final decoded = LearningGenerationTaskProgress.fromJson(progress.toJson());

    expect(decoded.completedWords, 3);
    expect(decoded.totalWords, 20);
  });

  test('running chunks become pending on resume', () {
    final resumed = testTaskSnapshot(runningChunkIndices: {1, 3})
        .markRunningChunksPending();

    expect(resumed.runningChunkIndices, isEmpty);
    expect(resumed.phase, LearningGenerationTaskPhase.running);
  });

  test('new non-terminal task expires after thirty days', () {
    final snapshot = testTaskSnapshot(updatedAt: DateTime.utc(2026, 10, 1));

    expect(snapshot.schemaVersion, 3);
    expect(
      snapshot.expiresAt,
      snapshot.updatedAt.add(const Duration(days: 30)),
    );
    expect(snapshot.isExpired(DateTime.utc(2026, 10, 31, 0, 0, 1)), isTrue);
    expect(snapshot.isExpired(DateTime.utc(2026, 10, 30, 23, 59, 59)), isFalse);
  });

  test('v1 failed task migrates to a resumable paused checkpoint', () {
    final migrated = LearningGenerationTaskSnapshot.fromJson(
      _v1FailedJson(completed: [reviewedChunk(index: 1)]),
    );

    expect(migrated.schemaVersion, 3);
    expect(migrated.retryPolicy.networkAutoRetryEnabled, isFalse);
    expect(migrated.expiresAt, migrated.updatedAt.add(const Duration(days: 7)));
    expect(migrated.phase, LearningGenerationTaskPhase.paused);
    expect(migrated.chunkCheckpoints[1].reviewedDraft, isNotNull);
  });

  test('legacy completed chunks seed completed word states', () {
    final migrated = LearningGenerationTaskSnapshot.fromJson(
      _v1FailedJson(completed: [reviewedChunk(index: 1)]),
    );

    final states = migrated.chunkCheckpoints[1].wordStates;
    expect(states, hasLength(1));
    expect(states.single.word.headword, 'commute');
    expect(states.single.reviewed?.headword, 'commute');
    expect(states.single.status, GenerationWordStatus.completed);
  });

  test('legacy completed chunk does not duplicate existing word states', () {
    final completed = reviewedChunk(index: 0);
    final existing = GenerationWordCheckpoint(
      word: const ExtractedWord(headword: 'existing'),
      reviewed: completed.draft.reviewed.words.first,
      status: GenerationWordStatus.completed,
    );
    final snapshot = testTaskSnapshot().copyWith(
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          reviewedDraft: completed.draft,
          wordStates: [existing],
        ),
      ],
      completedChunks: [completed],
    );

    final states = snapshot.chunkCheckpoints.first.wordStates;
    expect(states, hasLength(1));
    expect(states.single.word.headword, 'existing');
  });

  test('v1 failed task without completed chunks remains failed', () {
    final migrated = LearningGenerationTaskSnapshot.fromJson(_v1FailedJson());

    expect(migrated.phase, LearningGenerationTaskPhase.failed);
    expect(
      migrated.chunkCheckpoints.every(
        (checkpoint) => checkpoint.reviewedDraft == null,
      ),
      isTrue,
    );
  });

  test('v2 failed task with completed chunks stays failed', () {
    final failed = testTaskSnapshot(completedChunk: reviewedChunk(index: 0))
        .copyWith(phase: LearningGenerationTaskPhase.failed);

    final decoded = LearningGenerationTaskSnapshot.fromJson(failed.toJson());

    expect(decoded.phase, LearningGenerationTaskPhase.failed);
    expect(decoded.completedChunks.single.index, 0);
  });

  test('failed snapshots restore typed failures for the UI', () {
    final failure = GenerationFailure(
      kind: LearningGenerationFailureKind.network,
      category: GenerationFailureCategory.networkUncertain,
      action: GenerationFailureAction.retryNow,
      stage: LearningGenerationStage.generating,
      chunkIndex: 2,
    );
    final failed =
        testTaskSnapshot(
          completedChunk: reviewedChunk(index: 0),
          failedChunkIndices: {2},
        ).copyWith(
          phase: LearningGenerationTaskPhase.failed,
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              reviewedDraft: reviewedChunk(index: 0).draft,
            ),
            GenerationChunkCheckpoint(index: 2, failure: failure),
          ],
        );

    expect(failed.typedFailure, same(failure));

    final decoded = LearningGenerationTaskSnapshot.fromJson(failed.toJson());
    expect(decoded.typedFailure, isNotNull);
    expect(
      decoded.typedFailure!.category,
      GenerationFailureCategory.networkUncertain,
    );
  });

  test('legacy failed snapshots rebuild a typed failure from the kind', () {
    final failed = testTaskSnapshot().copyWith(
      phase: LearningGenerationTaskPhase.failed,
    );

    expect(failed.typedFailure, isNotNull);
    expect(
      failed.typedFailure!.category,
      GenerationFailureCategory.networkUncertain,
    );
    expect(failed.typedFailure!.action, GenerationFailureAction.retryNow);
  });

  test('checkpoint failure issues survive JSON round-trip', () {
    final failed = testTaskSnapshot(failedChunkIndices: {0}).copyWith(
      phase: LearningGenerationTaskPhase.paused,
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          failure: GenerationFailure(
            kind: LearningGenerationFailureKind.schemaInvalid,
            category: GenerationFailureCategory.output,
            action: GenerationFailureAction.viewIssues,
            stage: LearningGenerationStage.repairing,
            chunkIndex: 0,
            issues: const [
              LearningValidationError(
                path: 'words[0].questions[0].answers',
                message: '选择题必须恰好一个答案',
              ),
              LearningValidationError(
                path: 'words[0].forms',
                message: '必须包含原形',
              ),
            ],
          ),
        ),
      ],
    );

    final decoded = LearningGenerationTaskSnapshot.fromJson(failed.toJson());

    expect(decoded.typedFailure!.issues, hasLength(2));
    expect(
      decoded.typedFailure!.issues.first.path,
      'words[0].questions[0].answers',
    );
    expect(decoded.typedFailure!.issues.last.message, '必须包含原形');
  });

  test('snapshot failure issues survive JSON round-trip', () {
    final paused = testTaskSnapshot().copyWith(
      phase: LearningGenerationTaskPhase.paused,
      failureKind: LearningGenerationFailureKind.schemaInvalid,
      failureIssues: const [
        LearningValidationError(path: r'$', message: '学习资料至少需要一个单词'),
      ],
    );

    final decoded = LearningGenerationTaskSnapshot.fromJson(paused.toJson());

    expect(decoded.failureIssues, hasLength(1));
    expect(decoded.typedFailure!.issues.single.message, '学习资料至少需要一个单词');
  });

  test('legacy JSON without issue details still decodes', () {
    final json = testTaskSnapshot()
        .copyWith(
          phase: LearningGenerationTaskPhase.paused,
          failureKind: LearningGenerationFailureKind.schemaInvalid,
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              failure: GenerationFailure(
                kind: LearningGenerationFailureKind.schemaInvalid,
                category: GenerationFailureCategory.output,
                action: GenerationFailureAction.viewIssues,
                stage: LearningGenerationStage.repairing,
                chunkIndex: 0,
              ),
            ),
            GenerationChunkCheckpoint(index: 1),
            GenerationChunkCheckpoint(index: 2),
            GenerationChunkCheckpoint(index: 3),
          ],
        )
        .toJson();
    final checkpoint =
        (json['chunkCheckpoints']! as List<Object?>).first
            as Map<String, Object?>;
    (checkpoint['failure']! as Map<String, Object?>).remove('issues');
    json.remove('failureIssues');

    final decoded = LearningGenerationTaskSnapshot.fromJson(json);

    expect(decoded.failureIssues, isEmpty);
    expect(decoded.typedFailure!.issues, isEmpty);
  });

  test('snapshot failure issues are deduplicated and capped', () {
    final issues = [
      for (var index = 0; index < 100; index++)
        LearningValidationError(
          path: 'words[$index].questions[0]',
          message: '缺少答案',
        ),
    ];
    final paused = testTaskSnapshot().copyWith(
      phase: LearningGenerationTaskPhase.paused,
      failureKind: LearningGenerationFailureKind.schemaInvalid,
      failureIssues: issues,
    );

    final decoded = LearningGenerationTaskSnapshot.fromJson(paused.toJson());

    expect(decoded.failureIssues, hasLength(50));
    expect(decoded.failureIssues.first.path, 'words[0].questions[0]');
  });

  test('checkpoint and call counts survive JSON round-trip', () {
    final draft = reviewedChunk(index: 0).draft;
    final retryAt = DateTime.utc(2026, 10, 27, 9);
    final snapshot = testTaskSnapshot().copyWith(
      retryPolicy: const GenerationRetryPolicy(),
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          initialDraft: draft.initial,
          reviewedDraft: draft,
          repair: ChunkRepairCheckpoint(
            target: ChunkRepairTarget.review,
            invalidRawText: '{"words": "invalid"}',
            invalidValue: const {
              'words': 'invalid',
              'nested': {
                'items': [1, 2],
              },
            },
            errors: const [
              LearningValidationError(
                path: 'words',
                message: 'Must be an array.',
              ),
            ],
            currentWord: draft.initial.words.first,
            requireSingleWord: true,
          ),
          generationAttempts: 1,
          reviewAttempts: 2,
          repairAttempts: 3,
          networkAutoRetriesUsed: 1,
          failure: GenerationFailure.fromKind(
            LearningGenerationFailureKind.network,
            stage: LearningGenerationStage.generating,
            chunkIndex: 0,
            requestDefinitelyNotSent: true,
          ),
          nextAutoRetryAt: retryAt,
        ),
      ],
      callCounts: const GenerationCallCounts()
          .increment(GenerationCallCategory.compatibilityFallback)
          .increment(GenerationCallCategory.compatibilityFallback),
      draftFileId: 'draft.test',
    );

    final decoded = LearningGenerationTaskSnapshot.fromJson(snapshot.toJson());

    expect(decoded.schemaVersion, 3);
    expect(decoded.expiresAt, snapshot.expiresAt);
    expect(decoded.retryPolicy.networkAutoRetryEnabled, isTrue);
    expect(decoded.draftFileId, 'draft.test');
    expect(decoded.chunkCheckpoints[0].initialDraft, isNotNull);
    expect(decoded.chunkCheckpoints[0].networkAutoRetriesUsed, 1);
    expect(decoded.chunkCheckpoints[0].generationAttempts, 1);
    expect(decoded.chunkCheckpoints[0].reviewAttempts, 2);
    expect(decoded.chunkCheckpoints[0].repairAttempts, 3);
    expect(decoded.chunkCheckpoints[0].nextAutoRetryAt, retryAt);
    expect(
      decoded.chunkCheckpoints[0].failure?.kind,
      LearningGenerationFailureKind.network,
    );
    expect(
      decoded.chunkCheckpoints[0].failure?.requestDefinitelyNotSent,
      isTrue,
    );
    expect(
      decoded.chunkCheckpoints[0].repair?.target,
      ChunkRepairTarget.review,
    );
    expect(
      decoded.chunkCheckpoints[0].repair?.invalidRawText,
      '{"words": "invalid"}',
    );
    expect(decoded.chunkCheckpoints[0].repair?.invalidValue, {
      'words': 'invalid',
      'nested': {
        'items': [1, 2],
      },
    });
    expect(decoded.chunkCheckpoints[0].repair?.errors.single.path, 'words');
    expect(
      decoded.chunkCheckpoints[0].repair?.currentWord?.headword,
      'commute',
    );
    expect(decoded.chunkCheckpoints[0].repair?.requireSingleWord, isTrue);
    expect(
      decoded.callCounts.countFor(GenerationCallCategory.compatibilityFallback),
      2,
    );
    expect(decoded.completedChunks.single.index, 0);
  });

  test('legacy task domain keys are tolerated and dropped', () {
    final completed = reviewedChunk(index: 0);
    final json = testTaskSnapshot(completedChunk: completed).toJson();
    final completedChunk =
        (json['completedChunks']! as List<Object?>).single
            as Map<String, Object?>;
    final draftJson = completedChunk['draft']! as Map<String, Object?>;
    final reviewedJson = draftJson['reviewed']! as Map<String, Object?>;
    final completedWord =
        (reviewedJson['words']! as List<Object?>).single
            as Map<String, Object?>;
    // Simulate a task journal written before the domain field was removed.
    completedWord['domain'] = '交通';
    final checkpoint =
        (json['chunkCheckpoints']! as List<Object?>).first
            as Map<String, Object?>;
    checkpoint['repair'] = <String, Object?>{
      'target': ChunkRepairTarget.generation.name,
      'invalidRawText': '{}',
      'invalidValue': null,
      'errors': <Object?>[],
      'allowedDomains': <String>['交通'],
      'currentWord': completedWord,
      'requireSingleWord': false,
    };

    final decoded = LearningGenerationTaskSnapshot.fromJson(json);
    final roundTrip = decoded.toJson();
    final roundTripRepair =
        ((roundTrip['chunkCheckpoints']! as List<Object?>).first
                as Map<String, Object?>)['repair']!
            as Map<String, Object?>;
    final roundTripWord =
        roundTripRepair['currentWord']! as Map<String, Object?>;

    expect(
      decoded.chunkCheckpoints.first.repair?.currentWord?.headword,
      'commute',
    );
    expect(roundTripRepair.containsKey('allowedDomains'), isFalse);
    expect(roundTripWord.containsKey('domain'), isFalse);
  });

  test('checkpoint extraction and word states survive JSON round-trip', () {
    final draft = reviewedChunk(index: 0).draft;
    final word = draft.initial.words.first;
    const extractedWord = ExtractedWord(
      headword: 'commute',
      senseHint: 'regular travel',
      formHint: 'commutes',
    );
    final retryAt = DateTime.utc(2026, 10, 27, 9);
    final snapshot = testTaskSnapshot().copyWith(
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          initialDraft: draft.initial,
          extraction: const WordExtraction(
            title: '测试',
            description: '测试描述',
            language: LearningLanguage(code: 'en', name: '英语'),
            words: [extractedWord],
          ),
          wordStates: [
            GenerationWordCheckpoint(
              word: extractedWord,
              initial: word,
              reviewed: draft.reviewed.words.first,
              repair: const ChunkRepairCheckpoint(
                target: ChunkRepairTarget.extraction,
                invalidRawText: '{"words": "invalid"}',
              ),
              attempts: 2,
              networkAutoRetriesUsed: 1,
              failure: GenerationFailure.fromKind(
                LearningGenerationFailureKind.network,
                stage: LearningGenerationStage.generating,
                chunkIndex: 0,
                requestDefinitelyNotSent: true,
              ),
              nextAutoRetryAt: retryAt,
            ),
          ],
          extractAttempts: 1,
          extractNetworkAutoRetriesUsed: 1,
          extractRepair: const ChunkRepairCheckpoint(
            target: ChunkRepairTarget.extraction,
            invalidRawText: '{"words": "invalid"}',
          ),
        ),
      ],
    );

    final json = snapshot.toJson();
    final checkpointJson =
        (json['chunkCheckpoints']! as List<Object?>).first
            as Map<String, Object?>;
    expect(checkpointJson['wordExtraction'], isNotNull);
    final wordStateJson =
        (checkpointJson['wordStates']! as List<Object?>).single
            as Map<String, Object?>;
    expect(wordStateJson.keys.toSet(), {
      'word',
      'initial',
      'reviewed',
      'repair',
      'attempts',
      'networkAutoRetriesUsed',
      'componentNetworkAutoRetriesUsed',
      'failure',
      'nextAutoRetryAt',
      'core',
      'questions',
      'review',
      'reviewUnavailable',
      'repairContexts',
      'componentRepairResumeCounts',
      'status',
      'skipReason',
    });
    expect(wordStateJson['attempts'], 2);
    expect(wordStateJson['networkAutoRetriesUsed'], 1);

    final decoded = LearningGenerationTaskSnapshot.fromJson(json);
    final checkpoint = decoded.chunkCheckpoints.first;
    // The legacy rule only drops initialDraft when the chunk has neither an
    // extraction nor a reviewed draft; here extraction is present, so the
    // initial draft must be retained.
    expect(checkpoint.initialDraft?.title, draft.initial.title);
    expect(checkpoint.extraction?.title, '测试');
    expect(checkpoint.extraction?.description, '测试描述');
    expect(checkpoint.extraction?.language.code, 'en');
    expect(checkpoint.extraction?.language.name, '英语');
    expect(checkpoint.extraction?.words.single.headword, 'commute');
    expect(checkpoint.extraction?.words.single.senseHint, 'regular travel');
    expect(checkpoint.extraction?.words.single.formHint, 'commutes');
    expect(checkpoint.extractAttempts, 1);
    expect(checkpoint.extractNetworkAutoRetriesUsed, 1);
    expect(checkpoint.extractRepair?.target, ChunkRepairTarget.extraction);
    expect(checkpoint.extractRepair?.invalidRawText, '{"words": "invalid"}');

    final wordState = checkpoint.wordStates.single;
    expect(wordState.word.headword, 'commute');
    expect(wordState.word.senseHint, 'regular travel');
    expect(wordState.word.formHint, 'commutes');
    expect(wordState.initial?.headword, word.headword);
    expect(wordState.reviewed?.headword, draft.reviewed.words.first.headword);
    expect(wordState.repair?.target, ChunkRepairTarget.extraction);
    expect(wordState.attempts, 2);
    expect(wordState.networkAutoRetriesUsed, 1);
    expect(wordState.failure?.kind, LearningGenerationFailureKind.network);
    expect(wordState.failure?.requestDefinitelyNotSent, isTrue);
    expect(wordState.nextAutoRetryAt, retryAt);
  });

  test('legacy checkpoint without extraction drops initialDraft', () {
    final draft = reviewedChunk(index: 0).draft;
    final snapshot = testTaskSnapshot().copyWith(
      chunkCheckpoints: [
        GenerationChunkCheckpoint(index: 0, initialDraft: draft.initial),
      ],
    );

    final json = snapshot.toJson();
    final checkpointJson =
        (json['chunkCheckpoints']! as List<Object?>).first
            as Map<String, Object?>;
    expect(checkpointJson['initialDraft'], isNotNull);
    // Simulate a snapshot written before word-level checkpoints existed.
    for (final key in const [
      'extraction',
      'wordStates',
      'extractAttempts',
      'extractNetworkAutoRetriesUsed',
      'extractRepair',
    ]) {
      checkpointJson.remove(key);
    }

    final decoded = LearningGenerationTaskSnapshot.fromJson(json);
    final checkpoint = decoded.chunkCheckpoints.first;
    expect(checkpoint.initialDraft, isNull);
    expect(checkpoint.reviewedDraft, isNull);
    expect(checkpoint.extraction, isNull);
    expect(checkpoint.wordStates, isEmpty);
    expect(checkpoint.extractAttempts, 0);
    expect(checkpoint.extractNetworkAutoRetriesUsed, 0);
    expect(checkpoint.extractRepair, isNull);
  });

  test('v2 snapshot migrates without dropping completed words', () {
    final completed = reviewedChunk(index: 0);
    final v2Json = testTaskSnapshot(updatedAt: DateTime.utc(2026, 10, 1))
        .copyWith(
          schemaVersion: 2,
          chunks: const [
            LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
          ],
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              reviewedDraft: completed.draft,
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'commute'),
                  reviewed: completed.draft.reviewed.words.first,
                ),
              ],
            ),
          ],
        )
        .toJson();
    for (final key in const [
      'structuredOutputModes',
      'skippedWords',
      'skippedChunks',
    ]) {
      v2Json.remove(key);
    }

    final migrated = LearningGenerationTaskSnapshot.fromJson(v2Json);
    final checkpoint = migrated.chunkCheckpoints.single;

    expect(migrated.schemaVersion, 3);
    expect(migrated.taskId, 'learning.test');
    expect(migrated.packId, 'generated.test');
    expect(checkpoint.reviewedDraft, isNotNull);
    expect(checkpoint.wordStates.single.reviewed, isNotNull);
    expect(checkpoint.wordStates.single.status, GenerationWordStatus.completed);
    expect(migrated.structuredOutputModes, isEmpty);
    expect(migrated.skippedWords, isEmpty);
    expect(migrated.skippedChunks, isEmpty);
    expect(migrated.retryPolicy.networkAutoRetryEnabled, isTrue);
    expect(
      migrated.expiresAt,
      migrated.updatedAt.add(const Duration(days: 30)),
    );
  });

  test(
    'old initial-only word does not reuse the large JSON repair contract',
    () {
      final draft = reviewedChunk(index: 0).draft;
      final v2Json = testTaskSnapshot()
          .copyWith(
            schemaVersion: 2,
            chunks: const [
              LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
            ],
            chunkCheckpoints: [
              GenerationChunkCheckpoint(
                index: 0,
                initialDraft: draft.initial,
                wordStates: [
                  GenerationWordCheckpoint(
                    word: const ExtractedWord(headword: 'commute'),
                    initial: draft.initial.words.first,
                    repair: const ChunkRepairCheckpoint(
                      target: ChunkRepairTarget.generation,
                      invalidRawText: 'large legacy full-word JSON',
                    ),
                  ),
                ],
              ),
            ],
          )
          .toJson();
      for (final key in const [
        'structuredOutputModes',
        'skippedWords',
        'skippedChunks',
      ]) {
        v2Json.remove(key);
      }

      final state = LearningGenerationTaskSnapshot.fromJson(v2Json)
          .chunkCheckpoints
          .single
          .wordStates
          .single;

      expect(state.status, GenerationWordStatus.pending);
      expect(state.initial, isNull);
      expect(state.core, isNull);
      expect(state.questions, isEmpty);
      expect(state.repair, isNull);
      expect(state.repairContexts, isEmpty);
    },
  );

  test('skipped word state survives JSON round trip', () {
    final snapshot = testTaskSnapshot().copyWith(
      skippedWords: const [
        SkippedGeneratedWord(
          headword: 'commute',
          senseHint: 'regular travel',
          chunkIndex: 1,
          stage: LearningGenerationStage.generating,
          reason: WordSkipReason.coreInvalid,
        ),
      ],
      skippedChunks: const [
        SkippedGeneratedChunk(
          chunkIndex: 2,
          stage: LearningGenerationStage.extracting,
          reason: 'extractionInvalid',
        ),
      ],
    );

    final json = snapshot.toJson();
    expect(json['skippedWords'], [
      {
        'headword': 'commute',
        'senseHint': 'regular travel',
        'chunkIndex': 1,
        'stage': 'generating',
        'reason': 'coreInvalid',
      },
    ]);
    expect(json['skippedChunks'], [
      {'chunkIndex': 2, 'stage': 'extracting', 'reason': 'extractionInvalid'},
    ]);

    final restored = LearningGenerationTaskSnapshot.fromJson(json);
    expect(restored.skippedWords.single.headword, 'commute');
    expect(restored.skippedWords.single.senseHint, 'regular travel');
    expect(restored.skippedWords.single.chunkIndex, 1);
    expect(
      restored.skippedWords.single.stage,
      LearningGenerationStage.generating,
    );
    expect(restored.skippedWords.single.reason, WordSkipReason.coreInvalid);
    expect(restored.skippedChunks.single.chunkIndex, 2);
    expect(
      restored.skippedChunks.single.stage,
      LearningGenerationStage.extracting,
    );
    expect(restored.skippedChunks.single.reason, 'extractionInvalid');
  });

  test('skip models round trip through their own codecs', () {
    const word = SkippedGeneratedWord(
      headword: 'commute',
      chunkIndex: 3,
      stage: LearningGenerationStage.reviewing,
      reason: WordSkipReason.assemblyInvalid,
    );
    const chunk = SkippedGeneratedChunk(
      chunkIndex: 4,
      stage: LearningGenerationStage.extracting,
      reason: 'extractionInvalid',
    );

    final decodedWord = SkippedGeneratedWord.fromJson(word.toJson());
    final decodedChunk = SkippedGeneratedChunk.fromJson(chunk.toJson());

    expect(decodedWord.headword, 'commute');
    expect(decodedWord.senseHint, isNull);
    expect(decodedWord.chunkIndex, 3);
    expect(decodedWord.stage, LearningGenerationStage.reviewing);
    expect(decodedWord.reason, WordSkipReason.assemblyInvalid);
    expect(decodedChunk.chunkIndex, 4);
    expect(decodedChunk.stage, LearningGenerationStage.extracting);
    expect(decodedChunk.reason, 'extractionInvalid');
  });

  test('task draft keeps safe skipped-unit metadata for confirmation UI', () {
    final snapshot = testTaskSnapshot().copyWith(
      skippedWords: const [
        SkippedGeneratedWord(
          headword: 'commute',
          chunkIndex: 1,
          stage: LearningGenerationStage.generating,
          reason: WordSkipReason.coreInvalid,
        ),
      ],
      skippedChunks: const [
        SkippedGeneratedChunk(
          chunkIndex: 2,
          stage: LearningGenerationStage.extracting,
          reason: 'extractionInvalid',
        ),
      ],
    );

    final draft = draftFromSnapshot(
      snapshot,
      const LearningContentFile(packs: []),
    );

    expect(draft.skippedWords.single.headword, 'commute');
    expect(draft.skippedWords.single.reason, WordSkipReason.coreInvalid);
    expect(draft.skippedChunks.single.chunkIndex, 2);
    expect(draft.skippedChunks.single.reason, 'extractionInvalid');
  });

  test('structured output mode cache survives JSON round trip', () {
    final snapshot = testTaskSnapshot().copyWith(
      structuredOutputModes: const {
        'learning_word_core': StructuredOutputMode.toolCall,
      },
    );

    final json = snapshot.toJson();
    expect(json['structuredOutputModes'], {'learning_word_core': 'toolCall'});

    final restored = LearningGenerationTaskSnapshot.fromJson(json);
    expect(restored.structuredOutputModes, {
      'learning_word_core': StructuredOutputMode.toolCall,
    });
  });

  test('diagnostic counters survive JSON round trip with legacy defaults', () {
    final snapshot = testTaskSnapshot().copyWith(
      outputTruncatedCount: 2,
      repairRecoveredCount: 3,
      freshRetryRecoveredCount: 4,
    );

    final json = snapshot.toJson();
    expect(json['outputTruncatedCount'], 2);
    expect(json['repairRecoveredCount'], 3);
    expect(json['freshRetryRecoveredCount'], 4);

    final restored = LearningGenerationTaskSnapshot.fromJson(json);
    expect(restored.outputTruncatedCount, 2);
    expect(restored.repairRecoveredCount, 3);
    expect(restored.freshRetryRecoveredCount, 4);

    for (final key in const [
      'outputTruncatedCount',
      'repairRecoveredCount',
      'freshRetryRecoveredCount',
    ]) {
      json.remove(key);
    }
    final legacy = LearningGenerationTaskSnapshot.fromJson(json);
    expect(legacy.outputTruncatedCount, 0);
    expect(legacy.repairRecoveredCount, 0);
    expect(legacy.freshRetryRecoveredCount, 0);
  });

  test('resetting skipped units preserves diagnostic counters', () {
    final snapshot = testTaskSnapshot().copyWith(
      outputTruncatedCount: 2,
      repairRecoveredCount: 3,
      freshRetryRecoveredCount: 4,
      skippedWords: const [
        SkippedGeneratedWord(
          headword: 'commute',
          chunkIndex: 0,
          stage: LearningGenerationStage.generating,
          reason: WordSkipReason.coreInvalid,
        ),
      ],
      skippedChunks: const [
        SkippedGeneratedChunk(
          chunkIndex: 1,
          stage: LearningGenerationStage.extracting,
          reason: defaultSkippedChunkReason,
        ),
      ],
    );

    final reset = snapshot.resetSkippedUnits(DateTime.utc(2026, 11, 1));

    expect(reset.skippedWords, isEmpty);
    expect(reset.skippedChunks, isEmpty);
    expect(reset.outputTruncatedCount, 2);
    expect(reset.repairRecoveredCount, 3);
    expect(reset.freshRetryRecoveredCount, 4);
  });

  test('resetting a chunk-only gap clears the synthetic extraction', () {
    final completed = reviewedChunk(index: 0).draft;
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
    final wordExtraction = WordExtraction(
      title: '测试',
      description: '测试描述',
      language: const LearningLanguage(code: 'en', name: '英语'),
      words: const [ExtractedWord(headword: 'gap')],
    );
    final snapshot = testTaskSnapshot().copyWith(
      chunks: const [
        LearningMaterialChunk(index: 0, text: 'first'),
        LearningMaterialChunk(index: 1, text: 'second'),
        LearningMaterialChunk(index: 2, text: 'third'),
      ],
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          extraction: wordExtraction,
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
          extraction: wordExtraction,
          wordStates: const [
            GenerationWordCheckpoint(
              word: ExtractedWord(headword: 'gap'),
              status: GenerationWordStatus.skipped,
              skipReason: WordSkipReason.coreInvalid,
            ),
          ],
        ),
        GenerationChunkCheckpoint(
          index: 2,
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
          chunkIndex: 2,
          stage: LearningGenerationStage.extracting,
          reason: defaultSkippedChunkReason,
        ),
      ],
    );

    final reset = snapshot.resetSkippedUnits(DateTime.utc(2026, 11, 1));

    final completedReset = reset.chunkCheckpoints[0];
    expect(
      completedReset.reviewedDraft?.reviewed.words.single.headword,
      'commute',
    );
    expect(completedReset.extraction?.words.single.headword, 'gap');

    final wordOnlyReset = reset.chunkCheckpoints[1];
    expect(wordOnlyReset.extraction?.words.single.headword, 'gap');
    expect(
      wordOnlyReset.wordStates.single.status,
      GenerationWordStatus.pending,
    );

    final chunkReset = reset.chunkCheckpoints[2];
    expect(chunkReset.extraction, isNull);
    expect(chunkReset.reviewedDraft, isNull);
    expect(chunkReset.wordStates, isEmpty);
  });

  test('unknown structured output modes are discarded on load', () {
    final json = testTaskSnapshot().toJson();
    json['structuredOutputModes'] = <String, Object?>{
      'learning_word_core': 'toolCall',
      'unknown': 'provider response text',
      'wrongType': 42,
    };

    final restored = LearningGenerationTaskSnapshot.fromJson(json);

    expect(restored.structuredOutputModes, {
      'learning_word_core': StructuredOutputMode.toolCall,
    });
  });

  test('per-word component state survives JSON round trip', () {
    const core = WordCoreDraft(
      headword: 'commute',
      definitions: ['travel regularly'],
      examples: [],
      senseKey: 'commute',
      baseForm: LearningForm(key: 'base', text: 'commute'),
      alternateForms: [LearningForm(key: 'thirdPerson', text: 'commutes')],
    );
    const questions = [
      ChunkQuestionDraft(
        type: LearningQuestionType.choice,
        stem: 'commute means?',
        options: ['travel', 'stay'],
        answers: ['travel'],
      ),
    ];
    const review = WordReviewResult(
      verdict: WordReviewVerdict.fixable,
      findings: [
        WordReviewFinding(
          code: WordReviewFindingCode.formMismatch,
          formKey: 'thirdPerson',
        ),
      ],
    );
    const repair = WordComponentRepair(
      component: WordGenerationComponent.questions,
      invalidRawText: '{"questions": "invalid"}',
      errors: [
        LearningValidationError(
          path: 'questions',
          message: 'Must be an array.',
        ),
      ],
      targetFormKeys: {'thirdPerson'},
    );
    final snapshot = testTaskSnapshot().copyWith(
      chunkCheckpoints: [
        GenerationChunkCheckpoint(
          index: 0,
          wordStates: [
            GenerationWordCheckpoint(
              word: const ExtractedWord(headword: 'commute'),
              core: core,
              questions: questions,
              review: review,
              repairContexts: const [repair],
              componentRepairResumeCounts: const {
                WordGenerationComponent.core: 1,
                WordGenerationComponent.questions: 2,
              },
              status: GenerationWordStatus.skipped,
              skipReason: WordSkipReason.questionCoverageInvalid,
            ),
          ],
        ),
      ],
    );

    final state = LearningGenerationTaskSnapshot.fromJson(snapshot.toJson())
        .chunkCheckpoints
        .first
        .wordStates
        .single;

    expect(state.core?.headword, 'commute');
    expect(state.core?.baseForm.text, 'commute');
    expect(state.core?.alternateForms.single.key, 'thirdPerson');
    expect(state.questions.single.stem, 'commute means?');
    expect(state.review?.verdict, WordReviewVerdict.fixable);
    expect(
      state.review?.findings.single.code,
      WordReviewFindingCode.formMismatch,
    );
    expect(
      state.repairContexts.single.component,
      WordGenerationComponent.questions,
    );
    expect(
      state.repairContexts.single.invalidRawText,
      '{"questions": "invalid"}',
    );
    expect(state.repairContexts.single.targetFormKeys, {'thirdPerson'});
    expect(state.componentRepairResumeCounts, {
      WordGenerationComponent.core: 1,
      WordGenerationComponent.questions: 2,
    });
    expect(state.status, GenerationWordStatus.skipped);
    expect(state.skipReason, WordSkipReason.questionCoverageInvalid);
  });

  test('malformed component fields preserve valid completed words', () {
    final json = testTaskSnapshot()
        .copyWith(
          chunks: const [
            LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
          ],
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'commute'),
                  core: const WordCoreDraft(
                    headword: 'commute',
                    definitions: ['travel regularly'],
                    examples: [],
                    senseKey: 'commute',
                    baseForm: LearningForm(key: 'base', text: 'commute'),
                    alternateForms: [],
                  ),
                  questions: const [
                    ChunkQuestionDraft(
                      type: LearningQuestionType.choice,
                      stem: 'commute means?',
                      options: ['travel', 'stay'],
                      answers: ['travel'],
                    ),
                  ],
                  review: const WordReviewResult(
                    verdict: WordReviewVerdict.ok,
                    findings: [],
                  ),
                  repairContexts: const [
                    WordComponentRepair(
                      component: WordGenerationComponent.core,
                      invalidRawText: '{"headword": "bad"}',
                    ),
                  ],
                  status: GenerationWordStatus.completed,
                ),
                const GenerationWordCheckpoint(
                  word: ExtractedWord(headword: 'alpha'),
                  status: GenerationWordStatus.pending,
                ),
              ],
            ),
          ],
        )
        .toJson();
    final checkpointJson =
        (json['chunkCheckpoints']! as List<Object?>).first
            as Map<String, Object?>;
    final wordStates = checkpointJson['wordStates']! as List<Object?>;
    final badState = wordStates[1] as Map<String, Object?>;
    badState['core'] = <String, Object?>{
      'headword': 'alpha',
      'reading': 42,
      'partOfSpeech': null,
      'definitions': ['first'],
      'examples': <Object?>[],
      'senseKey': 'alpha',
      'baseForm': <String, Object?>{
        'key': 'base',
        'text': 'alpha',
        'label': null,
      },
      'alternateForms': <Object?>[],
    };
    badState['questions'] = <Object?>[
      42,
      <String, Object?>{
        'type': LearningQuestionType.choice.jsonValue,
        'stem': 'Which one?',
        'options': ['first', 'second'],
        'answers': ['first'],
        'explanation': null,
        'caseSensitive': null,
        'formKey': null,
      },
    ];
    badState['review'] = <String, Object?>{
      'verdict': 'fixable',
      'findings': [
        <String, Object?>{
          'code': WordReviewFindingCode.formMismatch.name,
          'formKey': 17,
          'questionIndex': null,
        },
      ],
    };
    badState['repairContexts'] = <Object?>[
      <String, Object?>{
        'component': WordGenerationComponent.core.name,
        'invalidRawText': ['raw provider output'],
        'invalidValue': null,
        'errors': <Object?>[],
        'targetFormKeys': <Object?>[],
      },
      <String, Object?>{
        'component': WordGenerationComponent.questions.name,
        'invalidRawText': '{"questions": "invalid"}',
        'invalidValue': null,
        'errors': <Object?>[],
        'targetFormKeys': <Object?>[],
      },
    ];

    final restored = LearningGenerationTaskSnapshot.fromJson(json);
    final states = restored.chunkCheckpoints.single.wordStates;
    expect(states, hasLength(2));

    final valid = states.first;
    expect(valid.status, GenerationWordStatus.completed);
    expect(valid.core?.headword, 'commute');
    expect(valid.questions.single.stem, 'commute means?');
    expect(valid.review?.verdict, WordReviewVerdict.ok);
    expect(valid.repairContexts.single.component, WordGenerationComponent.core);

    final bad = states.last;
    expect(bad.status, GenerationWordStatus.pending);
    expect(bad.core, isNull);
    expect(bad.questions, hasLength(1));
    expect(bad.questions.single.stem, 'Which one?');
    expect(bad.review?.verdict, WordReviewVerdict.fixable);
    expect(bad.review?.findings, isEmpty);
    expect(bad.repairContexts, hasLength(1));
    expect(
      bad.repairContexts.single.component,
      WordGenerationComponent.questions,
    );
    expect(
      bad.repairContexts.single.invalidRawText,
      '{"questions": "invalid"}',
    );
  });

  test('malformed legacy draft entries drop only the bad entry', () {
    final completed = reviewedChunk(index: 0);
    final json = testTaskSnapshot()
        .copyWith(
          chunks: const [
            LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
          ],
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              reviewedDraft: completed.draft,
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'commute'),
                  reviewed: completed.draft.reviewed.words.first,
                  status: GenerationWordStatus.completed,
                ),
              ],
            ),
          ],
        )
        .toJson();
    final checkpointJson =
        (json['chunkCheckpoints']! as List<Object?>).first
            as Map<String, Object?>;
    final stateJson =
        (checkpointJson['wordStates']! as List<Object?>).first
            as Map<String, Object?>;
    final reviewedJson = stateJson['reviewed']! as Map<String, Object?>;
    final questions = reviewedJson['questions']! as List<Object?>;
    reviewedJson['questions'] = <Object?>[...questions, 42];
    reviewedJson['examples'] = <Object?>[
      <String, Object?>{'text': 17, 'translation': null},
    ];

    final restored = LearningGenerationTaskSnapshot.fromJson(json);
    final checkpoint = restored.chunkCheckpoints.single;
    expect(checkpoint.reviewedDraft, isNotNull);
    final state = checkpoint.wordStates.single;
    expect(state.status, GenerationWordStatus.completed);
    expect(state.reviewed, isNotNull);
    expect(state.reviewed!.questions, hasLength(3));
    expect(state.reviewed!.questions.first.stem, 'commute 的意思？');
    expect(state.reviewed!.examples, isEmpty);
  });

  test('malformed retry metadata drops only the invalid fields', () {
    final json = testTaskSnapshot()
        .copyWith(
          chunks: const [
            LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
          ],
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'commute'),
                  reviewed: reviewedChunk(index: 0).draft.reviewed.words.single,
                  status: GenerationWordStatus.completed,
                ),
                const GenerationWordCheckpoint(
                  word: ExtractedWord(headword: 'alpha'),
                  status: GenerationWordStatus.pending,
                ),
              ],
            ),
          ],
        )
        .toJson();
    final progress = json['progress']! as Map<String, Object?>;
    progress['nextAutoRetryAt'] = 'not-a-date';
    final checkpointJson =
        (json['chunkCheckpoints']! as List<Object?>).first
            as Map<String, Object?>;
    checkpointJson['nextAutoRetryAt'] = 42;
    final badState =
        (checkpointJson['wordStates']! as List<Object?>)[1]
            as Map<String, Object?>;
    badState['failure'] = <String, Object?>{
      'kind': 42,
      'category': 'networkBeforeSend',
      'action': 'retryNow',
      'stage': 'generating',
    };
    badState['nextAutoRetryAt'] = 'not-a-date';
    badState['componentNetworkAutoRetriesUsed'] = <String, Object?>{
      WordGenerationComponent.core.name: 1,
    };

    final restored = LearningGenerationTaskSnapshot.fromJson(json);
    final states = restored.chunkCheckpoints.single.wordStates;

    expect(states, hasLength(2));
    expect(states.first.status, GenerationWordStatus.completed);
    expect(states.first.reviewed?.headword, 'commute');
    expect(states.last.failure, isNull);
    expect(states.last.nextAutoRetryAt, isNull);
    expect(
      states.last.componentNetworkAutoRetriesUsed[WordGenerationComponent.core],
      1,
    );
    expect(restored.progress.nextAutoRetryAt, isNull);
    expect(restored.chunkCheckpoints.single.nextAutoRetryAt, isNull);
  });

  test('malformed extraction checkpoint drops only that extraction', () {
    final valid = reviewedChunk(index: 0);
    final json = testTaskSnapshot()
        .copyWith(
          chunks: const [
            LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
            LearningMaterialChunk(index: 1, text: 'We reserve a table.'),
          ],
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              reviewedDraft: valid.draft,
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'commute'),
                  reviewed: valid.draft.reviewed.words.first,
                  status: GenerationWordStatus.completed,
                ),
              ],
            ),
            const GenerationChunkCheckpoint(index: 1),
          ],
        )
        .toJson();
    final checkpoints = json['chunkCheckpoints']! as List<Object?>;
    final badCheckpoint = checkpoints[1] as Map<String, Object?>;
    badCheckpoint['wordExtraction'] = <String, Object?>{
      'title': 'bad',
      'description': 'bad',
      'language': 17,
      'words': const [],
    };

    final restored = LearningGenerationTaskSnapshot.fromJson(json);

    expect(restored.chunkCheckpoints, hasLength(2));
    expect(
      restored.chunkCheckpoints.first.wordStates.single.status,
      GenerationWordStatus.completed,
    );
    expect(restored.chunkCheckpoints.last.extraction, isNull);
  });

  test('malformed reviewed draft checkpoint drops only that draft', () {
    final valid = reviewedChunk(index: 0);
    final json = testTaskSnapshot()
        .copyWith(
          chunks: const [
            LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
            LearningMaterialChunk(index: 1, text: 'We reserve a table.'),
          ],
          chunkCheckpoints: [
            GenerationChunkCheckpoint(
              index: 0,
              reviewedDraft: valid.draft,
              wordStates: [
                GenerationWordCheckpoint(
                  word: const ExtractedWord(headword: 'commute'),
                  reviewed: valid.draft.reviewed.words.first,
                  status: GenerationWordStatus.completed,
                ),
              ],
            ),
            GenerationChunkCheckpoint(
              index: 1,
              extraction: WordExtraction(
                title: '测试',
                description: '描述',
                language: const LearningLanguage(code: 'en', name: '英语'),
                words: const [ExtractedWord(headword: 'reserve')],
              ),
              wordStates: const [
                GenerationWordCheckpoint(
                  word: ExtractedWord(headword: 'reserve'),
                ),
              ],
            ),
          ],
        )
        .toJson();
    final checkpoints = json['chunkCheckpoints']! as List<Object?>;
    final badCheckpoint = checkpoints[1] as Map<String, Object?>;
    badCheckpoint['reviewedDraft'] = 42;

    final restored = LearningGenerationTaskSnapshot.fromJson(json);

    expect(restored.chunkCheckpoints.first.reviewedDraft, isNotNull);
    expect(restored.chunkCheckpoints.last.reviewedDraft, isNull);
    expect(
      restored.chunkCheckpoints.last.extraction?.words.single.headword,
      'reserve',
    );
    expect(
      restored.chunkCheckpoints.last.wordStates.single.word.headword,
      'reserve',
    );
  });

  test('unrecognized skipped chunk reasons are normalized on load', () {
    final json = testTaskSnapshot().toJson();
    json['skippedChunks'] = <Object?>[
      <String, Object?>{
        'chunkIndex': 2,
        'stage': LearningGenerationStage.extracting.name,
        'reason': 'provider leaked raw failure text',
      },
      <String, Object?>{
        'chunkIndex': 3,
        'stage': LearningGenerationStage.extracting.name,
        'reason': 42,
      },
      <String, Object?>{
        'chunkIndex': 4,
        'stage': LearningGenerationStage.extracting.name,
        'reason': 'extractionInvalid',
      },
    ];

    final restored = LearningGenerationTaskSnapshot.fromJson(json);

    expect(restored.skippedChunks, hasLength(3));
    expect(restored.skippedChunks.map((chunk) => chunk.reason).toList(), [
      'extractionInvalid',
      'extractionInvalid',
      'extractionInvalid',
    ]);
  });
}

Map<String, Object?> _v1FailedJson({
  List<CompletedLearningChunk> completed = const [],
}) {
  final json = testTaskSnapshot(
    completedChunk: completed.isEmpty ? null : completed.first,
    updatedAt: DateTime.utc(2026, 10, 1),
  ).toJson();
  for (final key in const [
    'schemaVersion',
    'expiresAt',
    'retryPolicy',
    'chunkCheckpoints',
    'callCounts',
    'draftFileId',
  ]) {
    json.remove(key);
  }
  json['phase'] = LearningGenerationTaskPhase.failed.name;
  json['completedChunks'] = completed
      .map((chunk) => chunk.toJson())
      .toList(growable: false);
  return json;
}

LearningGenerationTaskSnapshot testTaskSnapshot({
  CompletedLearningChunk? completedChunk,
  Set<int> runningChunkIndices = const {},
  Set<int> failedChunkIndices = const {},
  DateTime? updatedAt,
}) {
  final source = ExtractedLearningMaterial(
    kind: LearningMaterialKind.txt,
    fileName: 'notes.txt',
    text: 'She commutes by train.',
    sha256: 'b' * 64,
    pageCount: 0,
    textBearingPageCount: 0,
  );
  final now = DateTime.utc(2026, 10, 27, 8);
  return LearningGenerationTaskSnapshot(
    taskId: 'learning.test',
    packId: 'generated.test',
    phase: LearningGenerationTaskPhase.running,
    createdAt: now,
    updatedAt: updatedAt ?? now,
    exportedAt: now,
    language: const LearningLanguage(
      code: 'en',
      name: '英语',
      nativeName: 'English',
    ),
    model: LearningGenerationTaskModelSnapshot(
      profileId: 'profile-1',
      spaceId: SpaceId.guest(),
      displayName: '测试模型',
      protocol: LlmProtocol.openAiChatCompletions,
      baseUrl: 'http://127.0.0.1:8080',
      endpointPath: '/v1/chat/completions',
      modelId: 'test-model',
      authHeaderName: 'Authorization',
      authValueTemplate: 'Bearer {{apiKey}}',
      anthropicVersion: null,
      maxOutputTokens: 4096,
      extraHeaders: const {'X-Test': '1'},
      extraQuery: const {'q': '1'},
      createdAt: now,
      updatedAt: now,
    ),
    source: source,
    sourceFileName: 'notes.txt',
    chunks: const [
      LearningMaterialChunk(index: 0, text: 'She commutes by train.'),
      LearningMaterialChunk(index: 1, text: 'Further text.'),
      LearningMaterialChunk(index: 2, text: 'Last text.'),
      LearningMaterialChunk(index: 3, text: 'Extra text.'),
    ],
    completedChunks: [if (completedChunk != null) completedChunk],
    runningChunkIndices: runningChunkIndices,
    failedChunkIndices: failedChunkIndices,
    progress: const LearningGenerationTaskProgress(
      completedChunks: 1,
      totalChunks: 4,
      activeChunks: 2,
      stage: LearningGenerationStage.generating,
    ),
    failureKind: LearningGenerationFailureKind.network,
    readyFileJson: null,
    notices: const [
      GeneratedPackNotice(
        kind: GeneratedPackNoticeKind.formConflict,
        wordId: 'w.0001',
        message: 'first kept',
      ),
    ],
    wordChunkIndex: const {'w.0001': 0},
    reviewChangedCount: 1,
    conflictChoices: const {'pack.one': PackConflictChoice.replace},
  );
}

CompletedLearningChunk reviewedChunk({required int index}) {
  const draft = ChunkDraft(
    title: '测试',
    description: '测试描述',
    language: LearningLanguage(code: 'en', name: '英语'),
    words: [
      ChunkWordDraft(
        headword: 'commute',
        definitions: ['通勤'],
        senseKey: 'commute',
        forms: [LearningForm(key: 'base', text: 'commute', label: '原形')],
        questions: [
          ChunkQuestionDraft(
            type: LearningQuestionType.choice,
            stem: 'commute 的意思？',
            options: ['通勤', '住宿'],
            answers: ['通勤'],
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.fillBlank,
            stem: 'I ___ by train.',
            answers: ['commute'],
            formKey: 'base',
          ),
          ChunkQuestionDraft(
            type: LearningQuestionType.dictation,
            stem: '听写。',
            answers: ['commute'],
            formKey: 'base',
          ),
        ],
      ),
    ],
  );
  return CompletedLearningChunk(
    index: index,
    draft: const ReviewedChunkDraft(initial: draft, reviewed: draft),
  );
}
