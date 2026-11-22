import '../../local_learning/domain/learning_models.dart';

/// Why the pack assembler raised a non-fatal assembly notice.
enum GeneratedPackNoticeKind {
  /// A generated sense matched one existing local sense with high confidence.
  matchedExistingSense,

  /// Several existing senses overlap the generated one, so the new senseKey
  /// was kept and the possible duplicate is reported for later review.
  possibleDuplicate,

  /// Two chunk drafts used one form key with different surface text; the
  /// first text was kept.
  formConflict,
}

/// One non-fatal note produced while assembling a generated pack.
class GeneratedPackNotice {
  const GeneratedPackNotice({
    required this.kind,
    required this.wordId,
    this.message,
  });

  final GeneratedPackNoticeKind kind;

  /// Final `w.<index>` ID of the affected word inside the generated pack.
  final String wordId;
  final String? message;
}

/// The validated v3 content file plus assembly metadata.
class GeneratedPackMergeResult {
  GeneratedPackMergeResult({
    required this.file,
    required List<GeneratedPackNotice> notices,
    required Map<String, int> wordChunkIndex,
  }) : notices = List.unmodifiable(notices),
       wordChunkIndex = Map.unmodifiable(wordChunkIndex);

  /// Decoded after a full encode/decode validation pass, so [file] carries the
  /// computed per-pack `contentHash` values.
  final LearningContentFile file;

  /// Non-fatal notes keyed to final word IDs.
  final List<GeneratedPackNotice> notices;

  /// Final word ID to zero-based chunk index of its first contributing chunk.
  final Map<String, int> wordChunkIndex;
}
