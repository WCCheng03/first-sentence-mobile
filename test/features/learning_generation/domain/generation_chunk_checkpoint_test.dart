import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_gap_models.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_repair.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  test('word retry prefers the failed word counter', () {
    final checkpoint = GenerationChunkCheckpoint(
      index: 0,
      extractNetworkAutoRetriesUsed: 2,
      wordStates: [
        GenerationWordCheckpoint(
          word: const ExtractedWord(headword: 'alpha'),
          networkAutoRetriesUsed: 1,
          failure: GenerationFailure.fromKind(
            LearningGenerationFailureKind.network,
            stage: LearningGenerationStage.generating,
            chunkIndex: 0,
            requestDefinitelyNotSent: true,
          ),
          nextAutoRetryAt: DateTime.utc(2026, 1, 1),
        ),
      ],
    );

    expect(checkpoint.pendingNetworkAutoRetriesUsed, 1);
  });

  test('extraction repair network failure uses the extraction budget', () {
    // An inline output-repair call that fails with a network error persists
    // a chunk-level failure whose stage is `repairing`; its retry budget is
    // still the extraction call's, not the legacy chunk counter.
    final checkpoint = GenerationChunkCheckpoint(
      index: 0,
      extractNetworkAutoRetriesUsed: 1,
      failure: GenerationFailure.fromKind(
        LearningGenerationFailureKind.network,
        stage: LearningGenerationStage.repairing,
        chunkIndex: 0,
        requestDefinitelyNotSent: true,
      ),
      nextAutoRetryAt: DateTime.utc(2026, 1, 1),
    );

    expect(checkpoint.pendingNetworkAutoRetriesUsed, 1);
  });

  test('legacy chunk failure keeps the chunk-level counter', () {
    // Legacy snapshots charge the chunk counter and never touch the
    // extraction budget, so their retry token must keep working.
    final checkpoint = GenerationChunkCheckpoint(
      index: 0,
      networkAutoRetriesUsed: 1,
      failure: GenerationFailure.fromKind(
        LearningGenerationFailureKind.network,
        stage: LearningGenerationStage.generating,
        chunkIndex: 0,
        requestDefinitelyNotSent: true,
      ),
      nextAutoRetryAt: DateTime.utc(2026, 1, 1),
    );

    expect(checkpoint.pendingNetworkAutoRetriesUsed, 1);
  });

  test('word checkpoint defaults component state to pending', () {
    const state = GenerationWordCheckpoint(
      word: ExtractedWord(headword: 'alpha'),
    );

    expect(state.status, GenerationWordStatus.pending);
    expect(state.core, isNull);
    expect(state.questions, isEmpty);
    expect(state.review, isNull);
    expect(state.repairContexts, isEmpty);
    expect(state.skipReason, isNull);
  });

  test('word checkpoint copyWith preserves component state', () {
    const core = WordCoreDraft(
      headword: 'alpha',
      definitions: ['first'],
      examples: [],
      senseKey: 'alpha',
      baseForm: LearningForm(key: 'base', text: 'alpha'),
      alternateForms: [],
    );
    const questions = [
      ChunkQuestionDraft(
        type: LearningQuestionType.choice,
        stem: 'Which one?',
        options: ['first', 'second'],
        answers: ['first'],
      ),
    ];
    const review = WordReviewResult(
      verdict: WordReviewVerdict.fixable,
      findings: [WordReviewFinding(code: WordReviewFindingCode.formMismatch)],
    );
    const repair = WordComponentRepair(
      component: WordGenerationComponent.core,
      invalidRawText: '{"headword": "unknown"}',
    );
    final state = GenerationWordCheckpoint(
      word: const ExtractedWord(headword: 'alpha'),
      core: core,
      questions: questions,
      review: review,
      repairContexts: const [repair],
      status: GenerationWordStatus.skipped,
      skipReason: WordSkipReason.coreInvalid,
    );

    final copied = state.copyWith(
      questions: const [],
      status: GenerationWordStatus.pending,
      clearSkipReason: true,
    );

    expect(copied.word, same(state.word));
    expect(copied.core, same(core));
    expect(copied.questions, isEmpty);
    expect(copied.review, same(review));
    expect(copied.repairContexts, same(state.repairContexts));
    expect(copied.status, GenerationWordStatus.pending);
    expect(copied.skipReason, isNull);
  });
}
