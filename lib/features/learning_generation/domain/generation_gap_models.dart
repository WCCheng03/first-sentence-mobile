import '../data/learning_material_generator.dart';

/// Fixed default for a chunk-level gap with an absent or unknown reason.
const String defaultSkippedChunkReason = 'extractionInvalid';

/// Lifecycle state of one generated word checkpoint.
enum GenerationWordStatus { pending, completed, skipped }

/// Fixed, privacy-safe categories for a skipped generated word.
enum WordSkipReason { coreInvalid, questionCoverageInvalid, assemblyInvalid }

/// Safe metadata for one word that could not be generated.
///
/// Only fixed identifiers are carried here. Invalid provider output remains
/// in the encrypted task snapshot repair context and never reaches this
/// model, diagnostics or the resulting draft.
class SkippedGeneratedWord {
  const SkippedGeneratedWord({
    required this.headword,
    this.senseHint,
    required this.chunkIndex,
    required this.stage,
    required this.reason,
  });

  final String headword;
  final String? senseHint;
  final int chunkIndex;
  final LearningGenerationStage stage;
  final WordSkipReason reason;

  Map<String, Object?> toJson() => <String, Object?>{
    'headword': headword,
    'senseHint': senseHint,
    'chunkIndex': chunkIndex,
    'stage': stage.name,
    'reason': reason.name,
  };

  factory SkippedGeneratedWord.fromJson(Map<String, Object?> json) {
    final headword = json['headword'];
    final senseHint = json['senseHint'];
    final chunkIndex = json['chunkIndex'];
    return SkippedGeneratedWord(
      headword: headword is String ? headword : '',
      senseHint: senseHint is String ? senseHint : null,
      chunkIndex: chunkIndex is int ? chunkIndex : 0,
      stage: _stageFromName(json['stage']),
      reason: _skipReasonFromName(json['reason']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SkippedGeneratedWord &&
      other.headword == headword &&
      other.senseHint == senseHint &&
      other.chunkIndex == chunkIndex &&
      other.stage == stage &&
      other.reason == reason;

  @override
  int get hashCode =>
      Object.hash(headword, senseHint, chunkIndex, stage, reason);

  @override
  String toString() =>
      'SkippedGeneratedWord(headword: $headword, chunkIndex: $chunkIndex, '
      'stage: ${stage.name}, reason: ${reason.name})';
}

/// Safe metadata for one chunk that produced no usable words.
class SkippedGeneratedChunk {
  const SkippedGeneratedChunk({
    required this.chunkIndex,
    required this.stage,
    required this.reason,
  });

  final int chunkIndex;
  final LearningGenerationStage stage;

  /// A fixed gap category, never raw provider text or a validation message.
  final String reason;

  Map<String, Object?> toJson() => <String, Object?>{
    'chunkIndex': chunkIndex,
    'stage': stage.name,
    'reason': reason,
  };

  factory SkippedGeneratedChunk.fromJson(Map<String, Object?> json) {
    final chunkIndex = json['chunkIndex'];
    return SkippedGeneratedChunk(
      chunkIndex: chunkIndex is int ? chunkIndex : 0,
      stage: _stageFromName(json['stage']),
      reason: _safeChunkReason(json['reason']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SkippedGeneratedChunk &&
      other.chunkIndex == chunkIndex &&
      other.stage == stage &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(chunkIndex, stage, reason);

  @override
  String toString() =>
      'SkippedGeneratedChunk(chunkIndex: $chunkIndex, stage: ${stage.name}, '
      'reason: $reason)';
}

LearningGenerationStage _stageFromName(Object? value) {
  if (value is String) {
    for (final stage in LearningGenerationStage.values) {
      if (stage.name == value) {
        return stage;
      }
    }
  }
  return LearningGenerationStage.generating;
}

WordSkipReason _skipReasonFromName(Object? value) {
  if (value is String) {
    for (final reason in WordSkipReason.values) {
      if (reason.name == value) {
        return reason;
      }
    }
  }
  return WordSkipReason.coreInvalid;
}

String _safeChunkReason(Object? value) {
  if (value is String) {
    if (value == defaultSkippedChunkReason) {
      return defaultSkippedChunkReason;
    }
    for (final reason in WordSkipReason.values) {
      if (reason.name == value) {
        return value;
      }
    }
  }
  return defaultSkippedChunkReason;
}
