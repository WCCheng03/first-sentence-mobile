import '../../local_learning/domain/learning_models.dart';
import 'generated_pack_models.dart';
import 'generation_gap_models.dart';
import 'learning_material_chunker.dart';
import 'learning_generation_errors.dart';
import 'learning_material_models.dart';
import 'reviewed_chunk_draft.dart';

/// In-memory result of one end-to-end learning generation run.
///
/// The draft keeps the full pipeline context (source, chunks, reviewed chunk
/// drafts) so a failed chunk can be retried and words can be traced back to
/// their source excerpt, alongside the validated [LearningContentFile] that
/// the confirm page edits and finally imports.
class LearningGenerationDraft {
  LearningGenerationDraft({
    required this.source,
    required List<LearningMaterialChunk> chunks,
    required List<ReviewedChunkDraft> reviewedChunks,
    required this.file,
    required List<GeneratedPackNotice> notices,
    required Map<String, int> wordChunkIndex,
    required this.reviewChangedCount,
    this.failedChunkIndex,
    this.failureKind,
    List<SkippedGeneratedWord> skippedWords = const [],
    List<SkippedGeneratedChunk> skippedChunks = const [],
  }) : chunks = List.unmodifiable(chunks),
       reviewedChunks = List.unmodifiable(reviewedChunks),
       notices = List.unmodifiable(notices),
       wordChunkIndex = Map.unmodifiable(wordChunkIndex),
       skippedWords = List.unmodifiable(skippedWords),
       skippedChunks = List.unmodifiable(skippedChunks);

  /// Normalized source material the pack was generated from.
  final ExtractedLearningMaterial source;

  /// All source chunks of this run, including any failed one.
  final List<LearningMaterialChunk> chunks;

  /// Reviewed chunk drafts completed so far, in chunk order.
  final List<ReviewedChunkDraft> reviewedChunks;

  /// Validated v3 content file assembled from [reviewedChunks].
  final LearningContentFile file;

  /// Non-fatal assembly notes keyed to final word IDs.
  final List<GeneratedPackNotice> notices;

  /// Final word ID to zero-based source chunk index.
  final Map<String, int> wordChunkIndex;

  /// Words whose canonical JSON changed between initial draft and review.
  final int reviewChangedCount;

  /// Zero-based chunk index that failed, when the run stopped early.
  final int? failedChunkIndex;

  /// Why [failedChunkIndex] failed; null for a fully successful run.
  final LearningGenerationFailureKind? failureKind;

  /// Privacy-safe summaries of words that could not be generated.
  final List<SkippedGeneratedWord> skippedWords;

  /// Privacy-safe summaries of chunks that produced no usable words.
  final List<SkippedGeneratedChunk> skippedChunks;

  /// Whether this draft stopped early on a retryable chunk failure.
  bool get hasFailedChunk => failedChunkIndex != null;

  /// Drops extracted source text and raw chunk drafts after a successful
  /// import while retaining the validated content file for the success UI.
  LearningGenerationDraft withoutRawMaterial() {
    return LearningGenerationDraft(
      source: ExtractedLearningMaterial(
        kind: source.kind,
        fileName: source.fileName,
        text: '',
        sha256: source.sha256,
        pageCount: source.pageCount,
        textBearingPageCount: source.textBearingPageCount,
      ),
      chunks: const [],
      reviewedChunks: const [],
      file: file,
      notices: notices,
      wordChunkIndex: wordChunkIndex,
      reviewChangedCount: reviewChangedCount,
      failedChunkIndex: failedChunkIndex,
      failureKind: failureKind,
      skippedWords: skippedWords,
      skippedChunks: skippedChunks,
    );
  }

  /// Copies the draft with a new [file], preserving the pipeline context and
  /// the failure markers.
  LearningGenerationDraft copyWith({LearningContentFile? file}) {
    return LearningGenerationDraft(
      source: source,
      chunks: chunks,
      reviewedChunks: reviewedChunks,
      file: file ?? this.file,
      notices: notices,
      wordChunkIndex: wordChunkIndex,
      reviewChangedCount: reviewChangedCount,
      failedChunkIndex: failedChunkIndex,
      failureKind: failureKind,
      skippedWords: skippedWords,
      skippedChunks: skippedChunks,
    );
  }
}
