import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/data/learning_material_generator.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_chunk_checkpoint.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_failure.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/learning_generation_errors.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_models.dart';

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
}
