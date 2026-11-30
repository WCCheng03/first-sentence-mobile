import '../../local_learning/domain/learning_errors.dart';
import '../data/learning_material_generator.dart';
import 'chunk_draft_models.dart';
import 'generation_call_counts.dart';
import 'generation_failure.dart';
import 'generation_gap_models.dart';
import 'reviewed_chunk_draft.dart';
import 'word_component_repair.dart';
import 'word_generation_contracts.dart';
import 'word_extraction_models.dart';

/// The model call whose invalid output must be repaired.
enum ChunkRepairTarget { generation, review, wordReview, extraction }

/// Maps a generator call category to the component whose network retry
/// budget it consumes. Review-correction calls carry the adjusted category
/// here while their diagnostic category remains unchanged.
WordGenerationComponent? networkComponentForCallCategory(
  GenerationCallCategory? category,
) {
  return switch (category) {
    GenerationCallCategory.wordCore ||
    GenerationCallCategory.wordCoreRepair ||
    GenerationCallCategory.wordCoreFreshRetry => WordGenerationComponent.core,
    GenerationCallCategory.wordQuestions ||
    GenerationCallCategory.wordQuestionsRepair ||
    GenerationCallCategory.wordQuestionsFreshRetry =>
      WordGenerationComponent.questions,
    GenerationCallCategory.wordReview ||
    GenerationCallCategory.wordReviewCorrection ||
    GenerationCallCategory.manualWordReview ||
    GenerationCallCategory.reviewRepair => WordGenerationComponent.review,
    _ => null,
  };
}

/// Encrypted context for resuming only the failed repair call.
class ChunkRepairCheckpoint {
  const ChunkRepairCheckpoint({
    required this.target,
    required this.invalidRawText,
    this.invalidValue,
    this.errors = const [],
    this.currentWord,
    this.requireSingleWord = false,
  });

  final ChunkRepairTarget target;
  final String invalidRawText;
  final Map<String, Object?>? invalidValue;
  final List<LearningValidationError> errors;
  final ChunkWordDraft? currentWord;
  final bool requireSingleWord;
}

/// Authoritative persisted state for one generation chunk.
class GenerationChunkCheckpoint {
  const GenerationChunkCheckpoint({
    required this.index,
    this.initialDraft,
    this.reviewedDraft,
    this.repair,
    this.generationAttempts = 0,
    this.reviewAttempts = 0,
    this.repairAttempts = 0,
    this.networkAutoRetriesUsed = 0,
    this.failure,
    this.nextAutoRetryAt,
    this.extraction,
    this.wordStates = const [],
    this.extractAttempts = 0,
    this.extractNetworkAutoRetriesUsed = 0,
    this.extractRepair,
    this.extractRepairResumeCount = 0,
  });

  final int index;
  final ChunkDraft? initialDraft;
  final ReviewedChunkDraft? reviewedDraft;
  final ChunkRepairCheckpoint? repair;
  final int generationAttempts;
  final int reviewAttempts;
  final int repairAttempts;
  final int networkAutoRetriesUsed;
  final GenerationFailure? failure;
  final DateTime? nextAutoRetryAt;

  /// Extraction-stage result for the two-stage word flow.
  final WordExtraction? extraction;

  /// Per-word state persisted by the two-stage word flow.
  final List<GenerationWordCheckpoint> wordStates;
  final int extractAttempts;
  final int extractNetworkAutoRetriesUsed;
  final ChunkRepairCheckpoint? extractRepair;

  /// Resume count for the extraction component repair context.
  final int extractRepairResumeCount;

  /// Network auto-retry attempts already consumed by this chunk's pending
  /// retry.
  ///
  /// The two-stage pipeline counts word-level retries on [wordStates] and
  /// extraction retries on [extractNetworkAutoRetriesUsed]; the chunk-level
  /// [networkAutoRetriesUsed] counter only remains for legacy snapshots and
  /// is used as the fallback here.
  int get pendingNetworkAutoRetriesUsed {
    GenerationWordCheckpoint? failedWord;
    for (final word in wordStates) {
      if (word.failure == null) {
        continue;
      }
      if (word.nextAutoRetryAt != null) {
        return _wordNetworkRetriesUsed(word);
      }
      failedWord ??= word;
    }
    if (failedWord != null) {
      return _wordNetworkRetriesUsed(failedWord);
    }
    // Chunk-level failures belong to the extraction call in the two-stage
    // pipeline regardless of its persisted stage: an inline output repair
    // that fails also charges the extraction retry budget. Legacy snapshots
    // never touch the extraction budget, so they keep the chunk counter.
    if (failure != null &&
        (failure!.stage == LearningGenerationStage.extracting ||
            extractNetworkAutoRetriesUsed > 0)) {
      return extractNetworkAutoRetriesUsed;
    }
    return networkAutoRetriesUsed;
  }

  static int _wordNetworkRetriesUsed(GenerationWordCheckpoint word) {
    final component = networkComponentForCallCategory(
      word.failure?.callCategory,
    );
    if (component == null) {
      return word.networkAutoRetriesUsed;
    }
    return word.componentNetworkAutoRetriesUsed[component] ?? 0;
  }

  /// Copy used by pause normalization; only the retry deadline is mutable.
  GenerationChunkCheckpoint copyWith({
    DateTime? nextAutoRetryAt,
    bool clearNextAutoRetryAt = false,
    WordExtraction? extraction,
    bool clearExtraction = false,
    List<GenerationWordCheckpoint>? wordStates,
    int? extractAttempts,
    int? extractNetworkAutoRetriesUsed,
    ChunkRepairCheckpoint? extractRepair,
    bool clearExtractRepair = false,
    int? extractRepairResumeCount,
  }) {
    return GenerationChunkCheckpoint(
      index: index,
      initialDraft: initialDraft,
      reviewedDraft: reviewedDraft,
      repair: repair,
      generationAttempts: generationAttempts,
      reviewAttempts: reviewAttempts,
      repairAttempts: repairAttempts,
      networkAutoRetriesUsed: networkAutoRetriesUsed,
      failure: failure,
      nextAutoRetryAt: clearNextAutoRetryAt
          ? null
          : (nextAutoRetryAt ?? this.nextAutoRetryAt),
      extraction: clearExtraction ? null : (extraction ?? this.extraction),
      wordStates: wordStates ?? this.wordStates,
      extractAttempts: extractAttempts ?? this.extractAttempts,
      extractNetworkAutoRetriesUsed:
          extractNetworkAutoRetriesUsed ?? this.extractNetworkAutoRetriesUsed,
      extractRepair: clearExtractRepair
          ? null
          : (extractRepair ?? this.extractRepair),
      extractRepairResumeCount:
          extractRepairResumeCount ?? this.extractRepairResumeCount,
    );
  }
}

/// Persisted state for one word in the two-stage word flow.
class GenerationWordCheckpoint {
  const GenerationWordCheckpoint({
    required this.word,
    this.initial,
    this.reviewed,
    this.repair,
    this.core,
    this.questions = const [],
    this.review,
    this.reviewUnavailable = false,
    this.repairContexts = const [],
    this.componentRepairResumeCounts = const {},
    this.status = GenerationWordStatus.pending,
    this.skipReason,
    this.attempts = 0,
    this.networkAutoRetriesUsed = 0,
    this.componentNetworkAutoRetriesUsed = const {},
    this.failure,
    this.nextAutoRetryAt,
  });

  final ExtractedWord word;
  final ChunkWordDraft? initial;
  final ChunkWordDraft? reviewed;
  final ChunkRepairCheckpoint? repair;

  /// Decomposed component results for the small-contract word pipeline.
  final WordCoreDraft? core;
  final List<ChunkQuestionDraft> questions;
  final WordReviewResult? review;

  /// True when a real review attempt failed at the format level. Legacy
  /// completed words without a stored review are not counted as failures.
  final bool reviewUnavailable;
  final List<WordComponentRepair> repairContexts;
  final Map<WordGenerationComponent, int> componentRepairResumeCounts;
  final GenerationWordStatus status;
  final WordSkipReason? skipReason;

  final int attempts;
  final int networkAutoRetriesUsed;

  /// Pre-send network retries consumed by each decomposed component.
  final Map<WordGenerationComponent, int> componentNetworkAutoRetriesUsed;
  final GenerationFailure? failure;
  final DateTime? nextAutoRetryAt;

  GenerationWordCheckpoint copyWith({
    ChunkWordDraft? initial,
    ChunkWordDraft? reviewed,
    bool clearReviewed = false,
    ChunkRepairCheckpoint? repair,
    bool clearRepair = false,
    WordCoreDraft? core,
    bool clearCore = false,
    List<ChunkQuestionDraft>? questions,
    WordReviewResult? review,
    bool clearReview = false,
    bool? reviewUnavailable,
    List<WordComponentRepair>? repairContexts,
    Map<WordGenerationComponent, int>? componentRepairResumeCounts,
    GenerationWordStatus? status,
    WordSkipReason? skipReason,
    bool clearSkipReason = false,
    int? attempts,
    int? networkAutoRetriesUsed,
    Map<WordGenerationComponent, int>? componentNetworkAutoRetriesUsed,
    GenerationFailure? failure,
    bool clearFailure = false,
    DateTime? nextAutoRetryAt,
    bool clearNextAutoRetryAt = false,
  }) {
    return GenerationWordCheckpoint(
      word: word,
      initial: initial ?? this.initial,
      reviewed: clearReviewed ? null : (reviewed ?? this.reviewed),
      repair: clearRepair ? null : (repair ?? this.repair),
      core: clearCore ? null : (core ?? this.core),
      questions: questions ?? this.questions,
      review: clearReview ? null : (review ?? this.review),
      reviewUnavailable: reviewUnavailable ?? this.reviewUnavailable,
      repairContexts: repairContexts ?? this.repairContexts,
      componentRepairResumeCounts:
          componentRepairResumeCounts ?? this.componentRepairResumeCounts,
      status: status ?? this.status,
      skipReason: clearSkipReason ? null : (skipReason ?? this.skipReason),
      attempts: attempts ?? this.attempts,
      networkAutoRetriesUsed:
          networkAutoRetriesUsed ?? this.networkAutoRetriesUsed,
      componentNetworkAutoRetriesUsed:
          componentNetworkAutoRetriesUsed ??
          this.componentNetworkAutoRetriesUsed,
      failure: clearFailure ? null : (failure ?? this.failure),
      nextAutoRetryAt: clearNextAutoRetryAt
          ? null
          : (nextAutoRetryAt ?? this.nextAutoRetryAt),
    );
  }
}
