import 'dart:async';

import '../../local_ai/domain/llm_provider_models.dart';
import '../../local_ai/domain/space_id.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import '../data/learning_material_generator.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/generation_call_counts.dart';
import '../domain/generation_chunk_checkpoint.dart';
import '../domain/generation_gap_models.dart';
import '../domain/generation_failure.dart';
import '../domain/generation_retry_policy.dart';
import '../domain/validation_issue_counts.dart';
import '../domain/generated_pack_models.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_generation_draft.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/learning_material_models.dart';
import '../domain/reviewed_chunk_draft.dart';
import '../domain/word_component_repair.dart';
import '../domain/word_generation_contracts.dart';
import '../domain/word_extraction_models.dart';
import 'chunk_draft_json_codec.dart';

enum LearningGenerationTaskPhase {
  preparing,
  running,
  paused,
  awaitingMerge,
  merging,
  validating,
  ready,
  failed,
  cancelled,
  retryScheduled,
  expired,
  importing,
  imported,
}

/// In-memory signal that stops an automatic retry wait without cancelling the
/// task. Background message wiring deliberately lives outside this object.
class LearningGenerationTaskControl {
  final Completer<void> _stopAutoRetry = Completer<void>();
  bool _interruptRequested = false;

  Future<void> get stopAutoRetry => _stopAutoRetry.future;

  bool get stopAutoRetryRequested => _stopAutoRetry.isCompleted;

  void requestStopAutoRetry() {
    if (!_stopAutoRetry.isCompleted) {
      _stopAutoRetry.complete();
    }
  }

  /// Marks a graceful platform teardown (foreground-service destruction or OS
  /// stop). The run must then persist a resumable checkpoint instead of a
  /// user cancellation; only an explicit user cancel may delete the task.
  void requestInterrupt() {
    _interruptRequested = true;
  }

  bool get interruptRequested => _interruptRequested;
}

class LearningGenerationTaskProgress {
  const LearningGenerationTaskProgress({
    required this.completedChunks,
    required this.totalChunks,
    required this.activeChunks,
    this.stage = LearningGenerationStage.generating,
    this.currentChunkIndex,
    this.retryingChunks = const {},
    this.completedWords = 0,
    this.totalWords = 0,
    this.nextAutoRetryAt,
  });

  final int completedChunks;
  final int totalChunks;
  final int activeChunks;
  final LearningGenerationStage stage;
  final int? currentChunkIndex;
  final Set<int> retryingChunks;

  /// Words reviewed across chunks that have completed their extraction.
  final int completedWords;

  /// Expected word total; only chunks with a finished extraction count.
  final int totalWords;

  final DateTime? nextAutoRetryAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'completedChunks': completedChunks,
    'totalChunks': totalChunks,
    'activeChunks': activeChunks,
    'stage': stage.name,
    'currentChunkIndex': currentChunkIndex,
    'retryingChunks': retryingChunks.toList(growable: false)..sort(),
    'completedWords': completedWords,
    'totalWords': totalWords,
    'nextAutoRetryAt': nextAutoRetryAt?.toIso8601String(),
  };

  factory LearningGenerationTaskProgress.fromJson(Map<String, Object?> json) {
    return LearningGenerationTaskProgress(
      completedChunks: json['completedChunks'] as int? ?? 0,
      totalChunks: json['totalChunks'] as int? ?? 0,
      activeChunks: json['activeChunks'] as int? ?? 0,
      stage: LearningGenerationStage.values.byName(
        json['stage'] as String? ?? LearningGenerationStage.generating.name,
      ),
      currentChunkIndex: json['currentChunkIndex'] as int?,
      retryingChunks: (json['retryingChunks'] as List? ?? const [])
          .cast<int>()
          .toSet(),
      completedWords: json['completedWords'] as int? ?? 0,
      totalWords: json['totalWords'] as int? ?? 0,
      nextAutoRetryAt: _retryAtFromJson(json['nextAutoRetryAt']),
    );
  }
}

/// Privacy-safe, one-time notice shown after an expired task is cleaned.
class ExpiredGenerationNotice {
  const ExpiredGenerationNotice({
    required this.taskId,
    required this.expiredAt,
  });

  final String taskId;
  final DateTime expiredAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'taskId': taskId,
    'expiredAt': expiredAt.toIso8601String(),
  };

  factory ExpiredGenerationNotice.fromJson(Map<String, Object?> json) {
    return ExpiredGenerationNotice(
      taskId: json['taskId'] as String,
      expiredAt: DateTime.parse(json['expiredAt'] as String),
    );
  }
}

/// Network model fields needed by the background isolate. API keys are
/// deliberately absent; they remain in secure storage.
class LearningGenerationTaskModelSnapshot {
  const LearningGenerationTaskModelSnapshot({
    required this.profileId,
    required this.spaceId,
    required this.displayName,
    required this.protocol,
    required this.baseUrl,
    required this.endpointPath,
    required this.modelId,
    required this.createdAt,
    required this.updatedAt,
    this.authHeaderName,
    this.authValueTemplate,
    this.anthropicVersion,
    this.maxOutputTokens = defaultMaxOutputTokens,
    this.extraHeaders = const {},
    this.extraQuery = const {},
  });

  final String profileId;
  final SpaceId spaceId;
  final String displayName;
  final LlmProtocol protocol;
  final String baseUrl;
  final String endpointPath;
  final String modelId;
  final String? authHeaderName;
  final String? authValueTemplate;
  final String? anthropicVersion;
  final int maxOutputTokens;
  final Map<String, String> extraHeaders;
  final Map<String, String> extraQuery;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory LearningGenerationTaskModelSnapshot.fromProfile(LlmProfile profile) {
    return LearningGenerationTaskModelSnapshot(
      profileId: profile.id,
      spaceId: profile.spaceId,
      displayName: profile.displayName,
      protocol: profile.protocol,
      baseUrl: profile.baseUrl,
      endpointPath: profile.endpointPath,
      modelId: profile.modelId,
      authHeaderName: profile.authHeaderName,
      authValueTemplate: profile.authValueTemplate,
      anthropicVersion: profile.anthropicVersion,
      maxOutputTokens: profile.maxOutputTokens,
      extraHeaders: profile.extraHeaders,
      extraQuery: profile.extraQuery,
      createdAt: profile.createdAt,
      updatedAt: profile.updatedAt,
    );
  }

  LlmProfile toProfile() {
    return LlmProfile(
      id: profileId,
      spaceId: spaceId,
      displayName: displayName,
      protocol: protocol,
      baseUrl: baseUrl,
      endpointPath: endpointPath,
      modelId: modelId,
      authHeaderName: authHeaderName,
      authValueTemplate: authValueTemplate,
      anthropicVersion: anthropicVersion,
      maxOutputTokens: maxOutputTokens,
      extraHeaders: extraHeaders,
      extraQuery: extraQuery,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'profileId': profileId,
    'spaceId': spaceId.value,
    'displayName': displayName,
    'protocol': protocol.wire,
    'baseUrl': baseUrl,
    'endpointPath': endpointPath,
    'modelId': modelId,
    'authHeaderName': authHeaderName,
    'authValueTemplate': authValueTemplate,
    'anthropicVersion': anthropicVersion,
    'maxOutputTokens': maxOutputTokens,
    'extraHeaders': extraHeaders,
    'extraQuery': extraQuery,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
  };

  factory LearningGenerationTaskModelSnapshot.fromJson(
    Map<String, Object?> json,
  ) {
    return LearningGenerationTaskModelSnapshot(
      profileId: json['profileId'] as String,
      spaceId: SpaceId.parse(json['spaceId'] as String),
      displayName: json['displayName'] as String,
      protocol: LlmProtocol.fromWire(json['protocol']),
      baseUrl: json['baseUrl'] as String,
      endpointPath: json['endpointPath'] as String,
      modelId: json['modelId'] as String,
      authHeaderName: json['authHeaderName'] as String?,
      authValueTemplate: json['authValueTemplate'] as String?,
      anthropicVersion: json['anthropicVersion'] as String?,
      maxOutputTokens:
          json['maxOutputTokens'] as int? ?? defaultMaxOutputTokens,
      extraHeaders: (json['extraHeaders'] as Map? ?? const {})
          .cast<String, String>(),
      extraQuery: (json['extraQuery'] as Map? ?? const {})
          .cast<String, String>(),
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
    );
  }
}

class CompletedLearningChunk {
  const CompletedLearningChunk({required this.index, required this.draft});

  final int index;
  final ReviewedChunkDraft draft;

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'draft': const ChunkDraftJsonCodec().encodeReviewed(draft),
  };

  factory CompletedLearningChunk.fromJson(Map<String, Object?> json) {
    return CompletedLearningChunk(
      index: json['index'] as int,
      draft: const ChunkDraftJsonCodec().decodeReviewed(
        (json['draft'] as Map).cast<String, Object?>(),
      ),
    );
  }
}

List<GenerationChunkCheckpoint> _mergeLegacyCompletedChunks(
  List<GenerationChunkCheckpoint> checkpoints,
  List<CompletedLearningChunk>? completedChunks,
  int chunkCount,
) {
  final byIndex = <int, GenerationChunkCheckpoint>{
    for (final checkpoint in checkpoints) checkpoint.index: checkpoint,
  };
  if (completedChunks == null) {
    return _denseCheckpoints(byIndex, chunkCount);
  }

  final completedIndices = completedChunks.map((chunk) => chunk.index).toSet();
  for (final entry in byIndex.entries.toList(growable: false)) {
    final checkpoint = entry.value;
    if (checkpoint.reviewedDraft == null ||
        completedIndices.contains(checkpoint.index)) {
      continue;
    }
    byIndex[entry.key] = GenerationChunkCheckpoint(
      index: checkpoint.index,
      initialDraft: checkpoint.initialDraft,
      repair: checkpoint.repair,
      generationAttempts: checkpoint.generationAttempts,
      reviewAttempts: checkpoint.reviewAttempts,
      repairAttempts: checkpoint.repairAttempts,
      networkAutoRetriesUsed: checkpoint.networkAutoRetriesUsed,
      failure: checkpoint.failure,
      nextAutoRetryAt: checkpoint.nextAutoRetryAt,
      extraction: checkpoint.extraction,
      wordStates: checkpoint.wordStates,
      extractAttempts: checkpoint.extractAttempts,
      extractNetworkAutoRetriesUsed: checkpoint.extractNetworkAutoRetriesUsed,
      extractRepair: checkpoint.extractRepair,
    );
  }
  for (final completed in completedChunks) {
    final existing = byIndex[completed.index];
    final existingStates = existing?.wordStates ?? const [];
    final seedFromDraft = existingStates.isEmpty;
    byIndex[completed.index] = GenerationChunkCheckpoint(
      index: completed.index,
      initialDraft: existing?.initialDraft ?? completed.draft.initial,
      reviewedDraft: completed.draft,
      repair: existing?.repair,
      generationAttempts: existing?.generationAttempts ?? 0,
      reviewAttempts: existing?.reviewAttempts ?? 0,
      repairAttempts: existing?.repairAttempts ?? 0,
      networkAutoRetriesUsed: existing?.networkAutoRetriesUsed ?? 0,
      failure: existing?.failure,
      nextAutoRetryAt: existing?.nextAutoRetryAt,
      extraction:
          existing?.extraction ??
          (seedFromDraft ? _legacyExtraction(completed.draft) : null),
      wordStates: seedFromDraft
          ? _legacyWordStates(completed.draft)
          : existingStates,
      extractAttempts: existing?.extractAttempts ?? 0,
      extractNetworkAutoRetriesUsed:
          existing?.extractNetworkAutoRetriesUsed ?? 0,
      extractRepair: existing?.extractRepair,
    );
  }
  return _denseCheckpoints(byIndex, chunkCount);
}

/// Legacy completed chunks predate the per-word checkpoint model. Their
/// reviewed draft is the only record of which words were actually generated,
/// so it seeds the states used by progress and the minimum gate.
List<GenerationWordCheckpoint> _legacyWordStates(ReviewedChunkDraft draft) {
  final reviewedWords = draft.reviewed.words;
  final initialWords = draft.initial.words;
  return [
    for (var index = 0; index < reviewedWords.length; index++)
      GenerationWordCheckpoint(
        word: ExtractedWord(headword: reviewedWords[index].headword),
        initial: index < initialWords.length ? initialWords[index] : null,
        reviewed: reviewedWords[index],
        status: GenerationWordStatus.completed,
      ),
  ];
}

WordExtraction _legacyExtraction(ReviewedChunkDraft draft) {
  return WordExtraction(
    title: draft.reviewed.title,
    description: draft.reviewed.description,
    language: draft.reviewed.language,
    words: [
      for (final word in draft.reviewed.words)
        ExtractedWord(headword: word.headword),
    ],
  );
}

List<GenerationChunkCheckpoint> _denseCheckpoints(
  Map<int, GenerationChunkCheckpoint> byIndex,
  int chunkCount,
) {
  var maximumIndex = chunkCount - 1;
  for (final index in byIndex.keys) {
    if (index > maximumIndex) {
      maximumIndex = index;
    }
  }
  if (maximumIndex < 0) {
    return const [];
  }
  return List<GenerationChunkCheckpoint>.unmodifiable([
    for (var index = 0; index <= maximumIndex; index++)
      byIndex[index] ?? GenerationChunkCheckpoint(index: index),
  ]);
}

const int _currentSnapshotSchemaVersion = 3;
const Duration _schemaV1Retention = Duration(days: 7);
const Duration _schemaV2Retention = Duration(days: 30);

class LearningGenerationTaskSnapshot {
  LearningGenerationTaskSnapshot({
    required this.taskId,
    required this.packId,
    required this.phase,
    required this.createdAt,
    required this.updatedAt,
    required this.exportedAt,
    required this.model,
    required this.progress,
    this.schemaVersion = _currentSnapshotSchemaVersion,
    DateTime? expiresAt,
    this.retryPolicy = const GenerationRetryPolicy(),
    List<GenerationChunkCheckpoint> chunkCheckpoints = const [],
    List<CompletedLearningChunk>? completedChunks,
    this.callCounts = const GenerationCallCounts(),
    this.validationIssueCounts = const ValidationIssueCounts(),
    this.outputTruncatedCount = 0,
    this.repairRecoveredCount = 0,
    this.freshRetryRecoveredCount = 0,
    this.draftFileId,
    this.language,
    this.source,
    this.sourceFileName,
    List<LearningMaterialChunk> chunks = const [],
    Set<int> runningChunkIndices = const {},
    Set<int> failedChunkIndices = const {},
    this.failureKind,
    List<LearningValidationError> failureIssues = const [],
    this.readyFileJson,
    List<GeneratedPackNotice> notices = const [],
    Map<String, int> wordChunkIndex = const {},
    this.reviewChangedCount = 0,
    Map<String, PackConflictChoice> conflictChoices = const {},
    Map<String, StructuredOutputMode> structuredOutputModes = const {},
    List<SkippedGeneratedWord> skippedWords = const [],
    List<SkippedGeneratedChunk> skippedChunks = const [],
  }) : chunks = List.unmodifiable(chunks),
       chunkCheckpoints = List.unmodifiable(
         _mergeLegacyCompletedChunks(
           chunkCheckpoints,
           completedChunks,
           chunks.length,
         ),
       ),
       expiresAt =
           expiresAt ??
           updatedAt.add(
             schemaVersion < 2 ? _schemaV1Retention : _schemaV2Retention,
           ),
       runningChunkIndices = Set.unmodifiable(runningChunkIndices),
       failedChunkIndices = Set.unmodifiable(failedChunkIndices),
       failureIssues = normalizeLearningGenerationIssues(failureIssues),
       notices = List.unmodifiable(notices),
       wordChunkIndex = Map.unmodifiable(wordChunkIndex),
       conflictChoices = Map.unmodifiable(conflictChoices),
       structuredOutputModes = Map.unmodifiable(structuredOutputModes),
       skippedWords = List.unmodifiable(skippedWords),
       skippedChunks = List.unmodifiable(skippedChunks);

  final String taskId;
  final String packId;
  final LearningGenerationTaskPhase phase;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime exportedAt;
  final LearningGenerationTaskModelSnapshot model;
  final int schemaVersion;
  final DateTime expiresAt;
  final GenerationRetryPolicy retryPolicy;
  final List<GenerationChunkCheckpoint> chunkCheckpoints;
  final GenerationCallCounts callCounts;

  /// Redacted validation-error tally accumulated across repair attempts.
  final ValidationIssueCounts validationIssueCounts;

  /// Number of component attempts whose real provider finish reason was
  /// `length`. This is the persisted source for the redacted
  /// `outputTruncated` diagnostic flag.
  final int outputTruncatedCount;

  /// Successful targeted repairs, counted only when the repaired component is
  /// accepted. Review-driven corrections are excluded.
  final int repairRecoveredCount;

  /// Successful clean regenerations, counted only when the fresh component is
  /// accepted. Review-driven corrections are excluded.
  final int freshRetryRecoveredCount;
  final String? draftFileId;

  /// Catalog language explicitly selected by the user for this task.
  ///
  /// Null keeps compatibility with tasks created before language selection was
  /// introduced; those tasks retain the legacy automatic detection behavior.
  final LearningLanguage? language;
  final ExtractedLearningMaterial? source;
  final String? sourceFileName;
  final List<LearningMaterialChunk> chunks;

  /// Backward-compatible view derived only from [chunkCheckpoints].
  List<CompletedLearningChunk> get completedChunks => List.unmodifiable([
    for (final checkpoint in chunkCheckpoints)
      if (checkpoint.reviewedDraft != null)
        CompletedLearningChunk(
          index: checkpoint.index,
          draft: checkpoint.reviewedDraft!,
        ),
  ]);

  final Set<int> runningChunkIndices;
  final Set<int> failedChunkIndices;
  final LearningGenerationTaskProgress progress;
  final LearningGenerationFailureKind? failureKind;

  /// Snapshot-level details for finalization failures without a chunk owner.
  final List<LearningValidationError> failureIssues;

  /// Typed, privacy-safe failure for paused and failed tasks.
  ///
  /// Failed checkpoints carry the full typed failure. Persisted snapshots
  /// created before the typed model only store [failureKind]; those rebuild a
  /// conservative typed failure without changing the checkpoint schema.
  GenerationFailure? get typedFailure {
    for (final checkpoint in chunkCheckpoints) {
      if (checkpoint.failure == null) {
        continue;
      }
      if (failedChunkIndices.isEmpty ||
          failedChunkIndices.contains(checkpoint.index)) {
        return checkpoint.failure;
      }
    }
    final kind = failureKind;
    if (kind == null) {
      return null;
    }
    return GenerationFailure.fromKind(
      kind,
      stage: progress.stage,
      chunkIndex: failedChunkIndices.isEmpty
          ? null
          : failedChunkIndices.reduce(
              (left, right) => left < right ? left : right,
            ),
      issues: failureIssues,
    );
  }

  final String? readyFileJson;
  final List<GeneratedPackNotice> notices;
  final Map<String, int> wordChunkIndex;
  final int reviewChangedCount;
  final Map<String, PackConflictChoice> conflictChoices;

  /// Successful structured-output mode per schema name, scoped to this task.
  final Map<String, StructuredOutputMode> structuredOutputModes;

  /// Privacy-safe summary of words that could not be generated.
  final List<SkippedGeneratedWord> skippedWords;

  /// Privacy-safe summary of chunks that produced no usable words.
  final List<SkippedGeneratedChunk> skippedChunks;

  LearningGenerationTaskSnapshot copyWith({
    LearningGenerationTaskPhase? phase,
    DateTime? updatedAt,
    int? schemaVersion,
    DateTime? expiresAt,
    GenerationRetryPolicy? retryPolicy,
    List<GenerationChunkCheckpoint>? chunkCheckpoints,
    List<CompletedLearningChunk>? completedChunks,
    GenerationCallCounts? callCounts,
    ValidationIssueCounts? validationIssueCounts,
    int? outputTruncatedCount,
    int? repairRecoveredCount,
    int? freshRetryRecoveredCount,
    String? draftFileId,
    bool clearDraftFileId = false,
    LearningGenerationTaskModelSnapshot? model,
    LearningLanguage? language,
    ExtractedLearningMaterial? source,
    bool clearSource = false,
    String? sourceFileName,
    List<LearningMaterialChunk>? chunks,
    Set<int>? runningChunkIndices,
    Set<int>? failedChunkIndices,
    LearningGenerationTaskProgress? progress,
    LearningGenerationFailureKind? failureKind,
    bool clearFailure = false,
    List<LearningValidationError>? failureIssues,
    bool clearFailureIssues = false,
    String? readyFileJson,
    bool clearReadyFile = false,
    List<GeneratedPackNotice>? notices,
    Map<String, int>? wordChunkIndex,
    int? reviewChangedCount,
    Map<String, PackConflictChoice>? conflictChoices,
    Map<String, StructuredOutputMode>? structuredOutputModes,
    List<SkippedGeneratedWord>? skippedWords,
    List<SkippedGeneratedChunk>? skippedChunks,
  }) {
    final nextUpdatedAt = updatedAt ?? this.updatedAt;
    final nextExpiresAt =
        expiresAt ??
        (updatedAt == null
            ? this.expiresAt
            : nextUpdatedAt.add(this.expiresAt.difference(this.updatedAt)));
    return LearningGenerationTaskSnapshot(
      taskId: taskId,
      packId: packId,
      phase: phase ?? this.phase,
      createdAt: createdAt,
      updatedAt: nextUpdatedAt,
      exportedAt: exportedAt,
      model: model ?? this.model,
      schemaVersion: schemaVersion ?? this.schemaVersion,
      expiresAt: nextExpiresAt,
      retryPolicy: retryPolicy ?? this.retryPolicy,
      chunkCheckpoints: chunkCheckpoints ?? this.chunkCheckpoints,
      completedChunks: completedChunks,
      callCounts: callCounts ?? this.callCounts,
      validationIssueCounts:
          validationIssueCounts ?? this.validationIssueCounts,
      outputTruncatedCount: outputTruncatedCount ?? this.outputTruncatedCount,
      repairRecoveredCount: repairRecoveredCount ?? this.repairRecoveredCount,
      freshRetryRecoveredCount:
          freshRetryRecoveredCount ?? this.freshRetryRecoveredCount,
      draftFileId: clearDraftFileId ? null : (draftFileId ?? this.draftFileId),
      language: language ?? this.language,
      source: clearSource ? null : (source ?? this.source),
      sourceFileName: sourceFileName ?? this.sourceFileName,
      chunks: chunks ?? this.chunks,
      runningChunkIndices: runningChunkIndices ?? this.runningChunkIndices,
      failedChunkIndices: failedChunkIndices ?? this.failedChunkIndices,
      progress: progress ?? this.progress,
      failureKind: clearFailure ? null : (failureKind ?? this.failureKind),
      failureIssues: clearFailureIssues
          ? const []
          : (failureIssues ?? this.failureIssues),
      readyFileJson: clearReadyFile
          ? null
          : (readyFileJson ?? this.readyFileJson),
      notices: notices ?? this.notices,
      wordChunkIndex: wordChunkIndex ?? this.wordChunkIndex,
      reviewChangedCount: reviewChangedCount ?? this.reviewChangedCount,
      conflictChoices: conflictChoices ?? this.conflictChoices,
      structuredOutputModes:
          structuredOutputModes ?? this.structuredOutputModes,
      skippedWords: skippedWords ?? this.skippedWords,
      skippedChunks: skippedChunks ?? this.skippedChunks,
    );
  }

  LearningGenerationTaskSnapshot markRunningChunksPending() {
    return copyWith(
      phase: LearningGenerationTaskPhase.running,
      runningChunkIndices: const {},
      progress: LearningGenerationTaskProgress(
        completedChunks: completedChunks.length,
        totalChunks: progress.totalChunks,
        activeChunks: 0,
        stage: progress.stage,
      ),
    );
  }

  /// Restores only skipped words and skipped chunks for one explicit
  /// backfill run. Completed words, cumulative counters and the current ready
  /// draft stay in place until the run produces a new ready snapshot.
  LearningGenerationTaskSnapshot resetSkippedUnits(DateTime updatedAt) {
    final skippedChunkIndices = skippedChunks
        .map((chunk) => chunk.chunkIndex)
        .toSet();
    final checkpoints = [
      for (final checkpoint in chunkCheckpoints)
        _resetSkippedCheckpoint(checkpoint, skippedChunkIndices),
    ];
    return copyWith(
      phase: LearningGenerationTaskPhase.running,
      updatedAt: updatedAt,
      runningChunkIndices: const {},
      failedChunkIndices: const {},
      clearFailure: true,
      clearFailureIssues: true,
      skippedWords: const [],
      skippedChunks: const [],
      chunkCheckpoints: checkpoints,
      progress: LearningGenerationTaskProgress(
        completedChunks: checkpoints
            .where((checkpoint) => checkpoint.reviewedDraft != null)
            .length,
        totalChunks: progress.totalChunks,
        activeChunks: 0,
        stage: LearningGenerationStage.generating,
        completedWords: progress.completedWords,
        totalWords: progress.totalWords,
      ),
    );
  }

  bool isExpired(DateTime now) {
    if (phase == LearningGenerationTaskPhase.imported ||
        phase == LearningGenerationTaskPhase.cancelled ||
        phase == LearningGenerationTaskPhase.expired) {
      return false;
    }
    return !now.isBefore(expiresAt);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'taskId': taskId,
    'packId': packId,
    'phase': phase.name,
    'schemaVersion': schemaVersion,
    'expiresAt': expiresAt.toIso8601String(),
    'retryPolicy': retryPolicy.toJson(),
    'callCounts': callCounts.toJson(),
    'validationIssueCounts': validationIssueCounts.toJson(),
    'outputTruncatedCount': outputTruncatedCount,
    'repairRecoveredCount': repairRecoveredCount,
    'freshRetryRecoveredCount': freshRetryRecoveredCount,
    'draftFileId': draftFileId,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'exportedAt': exportedAt.toIso8601String(),
    'model': model.toJson(),
    'language': language == null ? null : _languageToJson(language!),
    'source': source == null ? null : _sourceToJson(source!),
    'sourceFileName': sourceFileName,
    'chunks': chunks
        .map(
          (chunk) => <String, Object?>{
            'index': chunk.index,
            'text': chunk.text,
          },
        )
        .toList(growable: false),
    'chunkCheckpoints': chunkCheckpoints.map(_checkpointToJson).toList(),
    'completedChunks': completedChunks
        .map((chunk) => chunk.toJson())
        .toList(growable: false),
    'runningChunkIndices': runningChunkIndices.toList(growable: false)..sort(),
    'failedChunkIndices': failedChunkIndices.toList(growable: false)..sort(),
    'progress': progress.toJson(),
    'failureKind': failureKind?.name,
    'failureIssues': failureIssues
        .map(
          (issue) => <String, Object?>{
            'path': issue.path,
            'message': issue.message,
          },
        )
        .toList(growable: false),
    'readyFileJson': readyFileJson,
    'notices': notices
        .map(
          (notice) => <String, Object?>{
            'kind': notice.kind.name,
            'wordId': notice.wordId,
            'message': notice.message,
          },
        )
        .toList(growable: false),
    'wordChunkIndex': wordChunkIndex,
    'reviewChangedCount': reviewChangedCount,
    'conflictChoices': conflictChoices.map(
      (key, value) => MapEntry(key, value.name),
    ),
    'structuredOutputModes': structuredOutputModes.map(
      (key, value) => MapEntry(key, value.name),
    ),
    'skippedWords': [for (final word in skippedWords) word.toJson()],
    'skippedChunks': [for (final chunk in skippedChunks) chunk.toJson()],
  };

  factory LearningGenerationTaskSnapshot.fromJson(Map<String, Object?> json) {
    final source = json['source'];
    final decodedSchemaVersion = json['schemaVersion'] as int? ?? 1;
    final isV1 = decodedSchemaVersion < 2;
    final isLegacy = decodedSchemaVersion < _currentSnapshotSchemaVersion;
    final createdAt = DateTime.parse(json['createdAt'] as String);
    final updatedAt = DateTime.parse(json['updatedAt'] as String);
    final exportedAt = DateTime.parse(json['exportedAt'] as String);
    final chunks = (json['chunks'] as List? ?? const [])
        .map(
          (raw) => LearningMaterialChunk(
            index: (raw as Map)['index'] as int,
            text: raw['text'] as String,
          ),
        )
        .toList(growable: false);
    final rawCheckpoints = json['chunkCheckpoints'];
    final hasCheckpointCollection = rawCheckpoints is List;
    final checkpoints = rawCheckpoints is List
        ? rawCheckpoints
              .map(
                (raw) => _checkpointFromJson(
                  (raw as Map).cast<String, Object?>(),
                  isLegacySnapshot: isLegacy,
                ),
              )
              .toList(growable: false)
        : <GenerationChunkCheckpoint>[];
    final completed = (json['completedChunks'] as List? ?? const [])
        .map(
          (raw) => CompletedLearningChunk.fromJson(
            (raw as Map).cast<String, Object?>(),
          ),
        )
        .toList(growable: false);
    final structuredOutputModes = _structuredOutputModesFromJson(
      json['structuredOutputModes'],
    );
    final skippedWords = _skippedWordsFromJson(json['skippedWords']);
    final skippedChunks = _skippedChunksFromJson(json['skippedChunks']);
    final savedPhase = LearningGenerationTaskPhase.values.byName(
      json['phase'] as String,
    );
    final hasRecoverableChunks =
        checkpoints.any((checkpoint) => checkpoint.reviewedDraft != null) ||
        (!hasCheckpointCollection && completed.isNotEmpty);
    final migratedPhase =
        isLegacy &&
            savedPhase == LearningGenerationTaskPhase.failed &&
            hasRecoverableChunks
        ? LearningGenerationTaskPhase.paused
        : savedPhase;
    final retryPolicyJson = json['retryPolicy'];
    final retryPolicy = isV1 || retryPolicyJson is! Map
        ? const GenerationRetryPolicy(networkAutoRetryEnabled: false)
        : GenerationRetryPolicy.fromJson(
            retryPolicyJson.cast<String, Object?>(),
          );
    final expiresAt = isV1
        ? updatedAt.add(_schemaV1Retention)
        : json['expiresAt'] is String
        ? DateTime.parse(json['expiresAt'] as String)
        : updatedAt.add(_schemaV2Retention);
    return LearningGenerationTaskSnapshot(
      taskId: json['taskId'] as String,
      packId: json['packId'] as String,
      phase: migratedPhase,
      schemaVersion: _currentSnapshotSchemaVersion,
      expiresAt: expiresAt,
      retryPolicy: retryPolicy,
      createdAt: createdAt,
      updatedAt: updatedAt,
      exportedAt: exportedAt,
      model: LearningGenerationTaskModelSnapshot.fromJson(
        (json['model'] as Map).cast<String, Object?>(),
      ),
      chunkCheckpoints: checkpoints,
      completedChunks: hasCheckpointCollection ? null : completed,
      callCounts: json['callCounts'] is Map
          ? GenerationCallCounts.fromJson(
              (json['callCounts'] as Map).cast<String, Object?>(),
            )
          : const GenerationCallCounts(),
      validationIssueCounts: json['validationIssueCounts'] is Map
          ? ValidationIssueCounts.fromJson(
              (json['validationIssueCounts'] as Map).cast<String, Object?>(),
            )
          : const ValidationIssueCounts(),
      outputTruncatedCount: json['outputTruncatedCount'] as int? ?? 0,
      repairRecoveredCount: json['repairRecoveredCount'] as int? ?? 0,
      freshRetryRecoveredCount: json['freshRetryRecoveredCount'] as int? ?? 0,
      draftFileId: json['draftFileId'] as String?,
      language: json['language'] == null
          ? null
          : _languageFromJson(
              (json['language'] as Map).cast<String, Object?>(),
            ),
      source: source == null
          ? null
          : _sourceFromJson((source as Map).cast<String, Object?>()),
      sourceFileName: json['sourceFileName'] as String?,
      chunks: chunks,
      runningChunkIndices: (json['runningChunkIndices'] as List? ?? const [])
          .cast<int>()
          .toSet(),
      failedChunkIndices: (json['failedChunkIndices'] as List? ?? const [])
          .cast<int>()
          .toSet(),
      progress: LearningGenerationTaskProgress.fromJson(
        (json['progress'] as Map).cast<String, Object?>(),
      ),
      failureKind: json['failureKind'] == null
          ? null
          : LearningGenerationFailureKind.values.byName(
              json['failureKind'] as String,
            ),
      failureIssues: (json['failureIssues'] as List? ?? const [])
          .map(
            (raw) => LearningValidationError(
              path: (raw as Map)['path'] as String,
              message: raw['message'] as String,
            ),
          )
          .toList(growable: false),
      readyFileJson: json['readyFileJson'] as String?,
      notices: (json['notices'] as List? ?? const [])
          .map(
            (raw) => GeneratedPackNotice(
              kind: GeneratedPackNoticeKind.values.byName(
                (raw as Map)['kind'] as String,
              ),
              wordId: raw['wordId'] as String,
              message: raw['message'] as String?,
            ),
          )
          .toList(growable: false),
      wordChunkIndex: (json['wordChunkIndex'] as Map? ?? const {})
          .cast<String, int>(),
      reviewChangedCount: json['reviewChangedCount'] as int? ?? 0,
      conflictChoices: (json['conflictChoices'] as Map? ?? const {}).map(
        (key, value) => MapEntry(
          key as String,
          PackConflictChoice.values.byName(value as String),
        ),
      ),
      structuredOutputModes: structuredOutputModes,
      skippedWords: skippedWords,
      skippedChunks: skippedChunks,
    );
  }
}

Map<String, StructuredOutputMode> _structuredOutputModesFromJson(Object? raw) {
  final modes = <String, StructuredOutputMode>{};
  if (raw is! Map) {
    return Map.unmodifiable(modes);
  }
  for (final entry in raw.entries) {
    final name = entry.key;
    final value = entry.value;
    if (name is! String || value is! String) {
      continue;
    }
    for (final mode in StructuredOutputMode.values) {
      if (mode.name == value) {
        modes[name] = mode;
        break;
      }
    }
  }
  return Map.unmodifiable(modes);
}

List<SkippedGeneratedWord> _skippedWordsFromJson(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  return List.unmodifiable([
    for (final entry in raw)
      if (entry is Map)
        SkippedGeneratedWord.fromJson(entry.cast<String, Object?>()),
  ]);
}

List<SkippedGeneratedChunk> _skippedChunksFromJson(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  return List.unmodifiable([
    for (final entry in raw)
      if (entry is Map)
        SkippedGeneratedChunk.fromJson(entry.cast<String, Object?>()),
  ]);
}

Map<String, Object?> _languageToJson(LearningLanguage language) {
  return <String, Object?>{
    'code': language.code,
    'name': language.name,
    'nativeName': language.nativeName,
  };
}

LearningLanguage _languageFromJson(Map<String, Object?> json) {
  return LearningLanguage(
    code: json['code'] as String,
    name: json['name'] as String,
    nativeName: json['nativeName'] as String?,
  );
}

Map<String, Object?> _sourceToJson(ExtractedLearningMaterial source) {
  return <String, Object?>{
    'kind': source.kind.sourceKind,
    'fileName': source.fileName,
    'text': source.text,
    'sha256': source.sha256,
    'pageCount': source.pageCount,
    'textBearingPageCount': source.textBearingPageCount,
  };
}

ExtractedLearningMaterial _sourceFromJson(Map<String, Object?> json) {
  final kind = switch (json['kind']) {
    'pdf' => LearningMaterialKind.pdf,
    'txt' => LearningMaterialKind.txt,
    'md' => LearningMaterialKind.markdown,
    _ => throw const FormatException('Unknown learning material kind.'),
  };
  return ExtractedLearningMaterial(
    kind: kind,
    fileName: json['fileName'] as String,
    text: json['text'] as String,
    sha256: json['sha256'] as String,
    pageCount: json['pageCount'] as int? ?? 0,
    textBearingPageCount: json['textBearingPageCount'] as int? ?? 0,
  );
}

Map<String, Object?> _checkpointToJson(GenerationChunkCheckpoint checkpoint) {
  const codec = ChunkDraftJsonCodec();
  return <String, Object?>{
    'index': checkpoint.index,
    'initialDraft': checkpoint.initialDraft == null
        ? null
        : codec.encode(checkpoint.initialDraft!),
    'reviewedDraft': checkpoint.reviewedDraft == null
        ? null
        : codec.encodeReviewed(checkpoint.reviewedDraft!),
    'repair': checkpoint.repair == null
        ? null
        : _repairCheckpointToJson(checkpoint.repair!),
    'generationAttempts': checkpoint.generationAttempts,
    'reviewAttempts': checkpoint.reviewAttempts,
    'repairAttempts': checkpoint.repairAttempts,
    'networkAutoRetriesUsed': checkpoint.networkAutoRetriesUsed,
    'failure': checkpoint.failure == null
        ? null
        : _generationFailureToJson(checkpoint.failure!),
    'nextAutoRetryAt': checkpoint.nextAutoRetryAt?.toIso8601String(),
    'wordExtraction': checkpoint.extraction == null
        ? null
        : _wordExtractionToJson(checkpoint.extraction!),
    'wordStates': [
      for (final state in checkpoint.wordStates) _wordCheckpointToJson(state),
    ],
    'extractAttempts': checkpoint.extractAttempts,
    'extractNetworkAutoRetriesUsed': checkpoint.extractNetworkAutoRetriesUsed,
    'extractRepair': checkpoint.extractRepair == null
        ? null
        : _repairCheckpointToJson(checkpoint.extractRepair!),
    'extractRepairResumeCount': checkpoint.extractRepairResumeCount,
  };
}

GenerationChunkCheckpoint _checkpointFromJson(
  Map<String, Object?> json, {
  bool isLegacySnapshot = false,
}) {
  const codec = ChunkDraftJsonCodec();
  final rawInitialDraft = _stringKeyedMap(json['initialDraft']);
  final rawReviewedDraft = _stringKeyedMap(json['reviewedDraft']);
  final repair = _stringKeyedMap(json['repair']);
  final failure = _stringKeyedMap(json['failure']);
  final extraction = _stringKeyedMap(json['wordExtraction']);
  final extractRepair = _stringKeyedMap(json['extractRepair']);
  final decodedInitialDraft = _decodeChunkDraft(codec, rawInitialDraft);
  // One-stage checkpoints that never produced a reviewed draft predate the
  // two-stage word flow; they are rerun from scratch, so their stale initial
  // draft is dropped on load.
  final initialDraftLoaded = extraction == null && rawReviewedDraft == null
      ? null
      : decodedInitialDraft;
  return GenerationChunkCheckpoint(
    index: json['index'] as int,
    initialDraft: initialDraftLoaded,
    reviewedDraft: _decodeReviewedChunkDraft(codec, rawReviewedDraft),
    repair: repair == null ? null : _decodeRepairCheckpoint(repair),
    generationAttempts: json['generationAttempts'] as int? ?? 0,
    reviewAttempts: json['reviewAttempts'] as int? ?? 0,
    repairAttempts: json['repairAttempts'] as int? ?? 0,
    networkAutoRetriesUsed: json['networkAutoRetriesUsed'] as int? ?? 0,
    failure: failure == null
        ? null
        : _decodeGenerationFailure(failure),
    nextAutoRetryAt: _retryAtFromJson(json['nextAutoRetryAt']),
    extraction: extraction == null
        ? null
        : _wordExtractionFromJson(extraction),
    wordStates: (json['wordStates'] as List? ?? const [])
        .map(
          (raw) => raw is Map
              ? _wordCheckpointFromJson(
                  raw.cast<String, Object?>(),
                  isLegacy: isLegacySnapshot,
                )
              : null,
        )
        .whereType<GenerationWordCheckpoint>()
        .toList(growable: false),
    extractAttempts: json['extractAttempts'] as int? ?? 0,
    extractNetworkAutoRetriesUsed:
        json['extractNetworkAutoRetriesUsed'] as int? ?? 0,
    extractRepair: extractRepair == null
        ? null
        : _decodeRepairCheckpoint(extractRepair),
    extractRepairResumeCount: json['extractRepairResumeCount'] is int
        ? json['extractRepairResumeCount'] as int
        : 0,
  );
}

Map<String, Object?> _wordExtractionToJson(WordExtraction extraction) {
  return <String, Object?>{
    'title': extraction.title,
    'description': extraction.description,
    'language': _languageToJson(extraction.language),
    'words': [for (final word in extraction.words) _extractedWordToJson(word)],
  };
}

WordExtraction? _wordExtractionFromJson(Map<String, Object?> json) {
  final title = _stringOrNull(json['title']);
  final description = _stringOrNull(json['description']);
  final language = _stringKeyedMap(json['language']);
  if (title == null || description == null || language == null) {
    return null;
  }
  LearningLanguage? decodedLanguage;
  try {
    decodedLanguage = _languageFromJson(language);
  } on Object {
    return null;
  }
  return WordExtraction(
    title: title,
    description: description,
    language: decodedLanguage,
    words: (json['words'] as List? ?? const [])
        .map(
          (raw) => raw is Map
              ? _extractedWordFromJson(_stringKeyedMap(raw) ?? const {})
              : null,
        )
        .whereType<ExtractedWord>()
        .toList(growable: false),
  );
}

ChunkDraft? _decodeChunkDraft(
  ChunkDraftJsonCodec codec,
  Map<String, Object?>? json,
) {
  if (json == null) {
    return null;
  }
  try {
    return codec.decode(json);
  } on Object {
    return null;
  }
}

ChunkRepairCheckpoint? _decodeRepairCheckpoint(Map<String, Object?> json) {
  try {
    return _repairCheckpointFromJson(json);
  } on Object {
    return null;
  }
}

GenerationFailure? _decodeGenerationFailure(Map<String, Object?> json) {
  try {
    return _generationFailureFromJson(json);
  } on Object {
    return null;
  }
}

ReviewedChunkDraft? _decodeReviewedChunkDraft(
  ChunkDraftJsonCodec codec,
  Map<String, Object?>? json,
) {
  if (json == null) {
    return null;
  }
  try {
    return codec.decodeReviewed(json);
  } on Object {
    return null;
  }
}

Map<String, Object?> _extractedWordToJson(ExtractedWord word) {
  return <String, Object?>{
    'headword': word.headword,
    'senseHint': word.senseHint,
    'formHint': word.formHint,
  };
}

ExtractedWord? _extractedWordFromJson(Map<String, Object?> json) {
  final headword = _stringOrNull(json['headword']);
  final senseHintRaw = json['senseHint'];
  final formHintRaw = json['formHint'];
  if (headword == null ||
      !_isOptionalString(senseHintRaw) ||
      !_isOptionalString(formHintRaw)) {
    return null;
  }
  return ExtractedWord(
    headword: headword,
    senseHint: _stringOrNull(senseHintRaw),
    formHint: _stringOrNull(formHintRaw),
  );
}

Map<String, Object?> _wordCheckpointToJson(GenerationWordCheckpoint state) {
  return <String, Object?>{
    'word': _extractedWordToJson(state.word),
    'initial': state.initial == null ? null : _chunkWordToJson(state.initial!),
    'reviewed': state.reviewed == null
        ? null
        : _chunkWordToJson(state.reviewed!),
    'repair': state.repair == null
        ? null
        : _repairCheckpointToJson(state.repair!),
    'core': state.core == null ? null : _wordCoreToJson(state.core!),
    'questions': [
      for (final question in state.questions) _questionDraftToJson(question),
    ],
    'review': state.review == null ? null : _wordReviewToJson(state.review!),
    'reviewUnavailable': state.reviewUnavailable,
    'repairContexts': [
      for (final repair in state.repairContexts)
        _wordComponentRepairToJson(repair),
    ],
    'componentRepairResumeCounts': {
      for (final entry in state.componentRepairResumeCounts.entries)
        entry.key.name: entry.value,
    },
    'status': state.status.name,
    'skipReason': state.skipReason?.name,
    'attempts': state.attempts,
    'networkAutoRetriesUsed': state.networkAutoRetriesUsed,
    'componentNetworkAutoRetriesUsed': {
      for (final entry in state.componentNetworkAutoRetriesUsed.entries)
        entry.key.name: entry.value,
    },
    'failure': state.failure == null
        ? null
        : _generationFailureToJson(state.failure!),
    'nextAutoRetryAt': state.nextAutoRetryAt?.toIso8601String(),
  };
}

GenerationWordCheckpoint? _wordCheckpointFromJson(
  Map<String, Object?> json, {
  bool isLegacy = false,
}) {
  final rawWord = json['word'];
  final decodedWord = rawWord is Map
      ? _extractedWordFromJson(rawWord.cast<String, Object?>())
      : null;
  if (decodedWord == null) {
    return null;
  }
  final initial = json['initial'];
  final reviewed = json['reviewed'];
  final repair = json['repair'];
  final failure = json['failure'];
  final decodedReviewed = reviewed is! Map
      ? null
      : _chunkWordFromJson(reviewed.cast<String, Object?>());
  // A v2 word state has no explicit status. Reviewed words stay completed;
  // initial-only words must rerun through the small component contracts and
  // must not reuse the incompatible large-JSON repair context.
  final isLegacyWordState = isLegacy || !json.containsKey('status');
  final legacyNeedsRerun = isLegacyWordState && decodedReviewed == null;
  final status = isLegacyWordState
      ? (decodedReviewed == null
            ? GenerationWordStatus.pending
            : GenerationWordStatus.completed)
      : _wordStatusFromName(json['status']);
  return GenerationWordCheckpoint(
    word: decodedWord,
    initial: legacyNeedsRerun || initial is! Map
        ? null
        : _chunkWordFromJson(initial.cast<String, Object?>()),
    reviewed: decodedReviewed,
    repair: legacyNeedsRerun || repair is! Map
        ? null
        : _repairCheckpointFromJson(repair.cast<String, Object?>()),
    core: isLegacyWordState ? null : _wordCoreFromJson(json['core']),
    questions: isLegacyWordState
        ? const []
        : _questionDraftsFromJson(json['questions']),
    review: isLegacyWordState ? null : _wordReviewFromJson(json['review']),
    reviewUnavailable: json['reviewUnavailable'] is bool
        ? json['reviewUnavailable'] as bool
        : false,
    repairContexts: isLegacyWordState
        ? const []
        : _wordComponentRepairsFromJson(json['repairContexts']),
    componentRepairResumeCounts: isLegacyWordState
        ? const {}
        : _componentRepairResumeCountsFromJson(
            json['componentRepairResumeCounts'],
          ),
    status: status,
    skipReason: isLegacyWordState
        ? null
        : _skipReasonFromName(json['skipReason']),
    attempts: json['attempts'] is int ? json['attempts'] as int : 0,
    networkAutoRetriesUsed: json['networkAutoRetriesUsed'] is int
        ? json['networkAutoRetriesUsed'] as int
        : 0,
    componentNetworkAutoRetriesUsed:
        _componentNetworkRetryCountsFromJson(
          json['componentNetworkAutoRetriesUsed'],
        ),
    failure: _decodeGenerationFailure(_stringKeyedMap(failure) ?? const {}),
    nextAutoRetryAt: _retryAtFromJson(json['nextAutoRetryAt']),
  );
}

GenerationWordStatus _wordStatusFromName(Object? value) {
  if (value is String) {
    for (final status in GenerationWordStatus.values) {
      if (status.name == value) {
        return status;
      }
    }
  }
  return GenerationWordStatus.pending;
}

WordSkipReason? _skipReasonFromName(Object? value) {
  if (value is String) {
    for (final reason in WordSkipReason.values) {
      if (reason.name == value) {
        return reason;
      }
    }
  }
  return null;
}

bool _isOptionalString(Object? value) => value == null || value is String;

GenerationChunkCheckpoint _resetSkippedCheckpoint(
  GenerationChunkCheckpoint checkpoint,
  Set<int> skippedChunkIndices,
) {
  final hasSkippedWord = checkpoint.wordStates.any(
    (word) => word.status == GenerationWordStatus.skipped,
  );
  final isSkippedChunk = skippedChunkIndices.contains(checkpoint.index);
  final clearReviewedDraft =
      isSkippedChunk || hasSkippedWord;
  if (!clearReviewedDraft && !hasSkippedWord) {
    return checkpoint;
  }
  return GenerationChunkCheckpoint(
    index: checkpoint.index,
    initialDraft: checkpoint.initialDraft,
    reviewedDraft: clearReviewedDraft ? null : checkpoint.reviewedDraft,
    repair: clearReviewedDraft ? null : checkpoint.repair,
    generationAttempts: checkpoint.generationAttempts,
    reviewAttempts: checkpoint.reviewAttempts,
    repairAttempts: checkpoint.repairAttempts,
    networkAutoRetriesUsed: checkpoint.networkAutoRetriesUsed,
    failure: clearReviewedDraft ? null : checkpoint.failure,
    nextAutoRetryAt: clearReviewedDraft ? null : checkpoint.nextAutoRetryAt,
    extraction: isSkippedChunk ? null : checkpoint.extraction,
    wordStates: isSkippedChunk
        ? const []
        : List.unmodifiable([
            for (final word in checkpoint.wordStates) _resetSkippedWord(word),
          ]),
    extractAttempts: checkpoint.extractAttempts,
    extractNetworkAutoRetriesUsed: checkpoint.extractNetworkAutoRetriesUsed,
    extractRepair: clearReviewedDraft ? null : checkpoint.extractRepair,
    extractRepairResumeCount: checkpoint.extractRepairResumeCount,
  );
}

/// Starts a skipped word over with a fresh repair/fresh-generation budget.
/// Its cumulative attempt counters stay with the checkpoint.
GenerationWordCheckpoint _resetSkippedWord(GenerationWordCheckpoint word) {
  if (word.status != GenerationWordStatus.skipped) {
    return word;
  }
  return GenerationWordCheckpoint(
    word: word.word,
    attempts: word.attempts,
    networkAutoRetriesUsed: word.networkAutoRetriesUsed,
    componentNetworkAutoRetriesUsed: word.componentNetworkAutoRetriesUsed,
  );
}

bool _isOptionalBool(Object? value) => value == null || value is bool;

String? _stringOrNull(Object? value) => value is String ? value : null;

DateTime? _retryAtFromJson(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

List<String>? _strictStringList(Object? raw) {
  if (raw is! List) {
    return null;
  }
  final result = <String>[];
  for (final value in raw) {
    if (value is! String) {
      return null;
    }
    result.add(value);
  }
  return List.unmodifiable(result);
}

List<String>? _optionalStringList(Object? raw) {
  if (raw == null) {
    return const <String>[];
  }
  return _strictStringList(raw);
}

Map<String, Object?>? _stringKeyedMap(Object? raw) {
  if (raw == null) {
    return null;
  }
  if (raw is! Map) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in raw.entries) {
    if (entry.key is! String) {
      return null;
    }
    result[entry.key as String] = entry.value;
  }
  return Map.unmodifiable(result);
}

Map<String, Object?> _wordCoreToJson(WordCoreDraft core) {
  return <String, Object?>{
    'headword': core.headword,
    'reading': core.reading,
    'partOfSpeech': core.partOfSpeech,
    'definitions': core.definitions,
    'examples': [for (final example in core.examples) _exampleToJson(example)],
    'senseKey': core.senseKey,
    'baseForm': _formToJson(core.baseForm),
    'alternateForms': [
      for (final form in core.alternateForms) _formToJson(form),
    ],
  };
}

WordCoreDraft? _wordCoreFromJson(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final json = raw.cast<String, Object?>();
  final headword = _stringOrNull(json['headword']);
  final senseKey = _stringOrNull(json['senseKey']);
  final definitions = _strictStringList(json['definitions']);
  final readingRaw = json['reading'];
  final partOfSpeechRaw = json['partOfSpeech'];
  final examplesRaw = json['examples'];
  final alternateFormsRaw = json['alternateForms'];
  final baseForm = _formFromJson(json['baseForm']);
  if (headword == null ||
      senseKey == null ||
      definitions == null ||
      baseForm == null ||
      !_isOptionalString(readingRaw) ||
      !_isOptionalString(partOfSpeechRaw) ||
      (examplesRaw != null && examplesRaw is! List) ||
      (alternateFormsRaw != null && alternateFormsRaw is! List)) {
    return null;
  }
  return WordCoreDraft(
    headword: headword,
    reading: _stringOrNull(readingRaw),
    partOfSpeech: _stringOrNull(partOfSpeechRaw),
    definitions: definitions,
    examples: _examplesFromJson(examplesRaw),
    senseKey: senseKey,
    baseForm: baseForm,
    alternateForms: _formsFromJson(alternateFormsRaw),
  );
}

Map<String, Object?> _formToJson(LearningForm form) {
  return <String, Object?>{
    'key': form.key,
    'text': form.text,
    'label': form.label,
  };
}

LearningForm? _formFromJson(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final json = raw.cast<String, Object?>();
  final text = _stringOrNull(json['text']);
  final keyRaw = json['key'];
  final labelRaw = json['label'];
  if (text == null ||
      !_isOptionalString(keyRaw) ||
      !_isOptionalString(labelRaw)) {
    return null;
  }
  return LearningForm(
    key: keyRaw is String ? keyRaw : 'base',
    text: text,
    label: _stringOrNull(labelRaw),
  );
}

List<LearningForm> _formsFromJson(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  return List.unmodifiable(raw.map(_formFromJson).whereType<LearningForm>());
}

Map<String, Object?> _exampleToJson(LearningExample example) {
  return <String, Object?>{
    'text': example.text,
    'translation': example.translation,
  };
}

List<LearningExample> _examplesFromJson(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  final examples = <LearningExample>[];
  for (final entry in raw) {
    if (entry is! Map) {
      continue;
    }
    final json = entry.cast<String, Object?>();
    final text = _stringOrNull(json['text']);
    final translationRaw = json['translation'];
    if (text == null || !_isOptionalString(translationRaw)) {
      continue;
    }
    examples.add(
      LearningExample(text: text, translation: _stringOrNull(translationRaw)),
    );
  }
  return List.unmodifiable(examples);
}

Map<String, Object?> _wordReviewToJson(WordReviewResult review) {
  return <String, Object?>{
    'verdict': review.verdict.name,
    'findings': [
      for (final finding in review.findings)
        <String, Object?>{
          'code': finding.code.name,
          'formKey': finding.formKey,
          'questionIndex': finding.questionIndex,
        },
    ],
  };
}

WordReviewResult? _wordReviewFromJson(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final json = raw.cast<String, Object?>();
  WordReviewVerdict? verdict;
  final verdictName = _stringOrNull(json['verdict']);
  for (final candidate in WordReviewVerdict.values) {
    if (candidate.name == verdictName) {
      verdict = candidate;
      break;
    }
  }
  final rawFindings = json['findings'];
  if (verdict == null || rawFindings is! List) {
    return null;
  }
  final findings = <WordReviewFinding>[];
  for (final entry in rawFindings) {
    if (entry is! Map) {
      continue;
    }
    final findingJson = entry.cast<String, Object?>();
    WordReviewFindingCode? code;
    final codeName = _stringOrNull(findingJson['code']);
    for (final candidate in WordReviewFindingCode.values) {
      if (candidate.name == codeName) {
        code = candidate;
        break;
      }
    }
    final formKeyRaw = findingJson['formKey'];
    final rawIndex = findingJson['questionIndex'];
    if (code == null ||
        !_isOptionalString(formKeyRaw) ||
        (rawIndex != null && rawIndex is! int) ||
        (rawIndex is int && rawIndex < 0)) {
      continue;
    }
    findings.add(
      WordReviewFinding(
        code: code,
        formKey: _stringOrNull(formKeyRaw),
        questionIndex: rawIndex is int ? rawIndex : null,
      ),
    );
  }
  return WordReviewResult(
    verdict: verdict,
    findings: List.unmodifiable(findings),
  );
}

Map<String, Object?> _wordComponentRepairToJson(WordComponentRepair repair) {
  return <String, Object?>{
    'component': repair.component.name,
    'invalidRawText': repair.invalidRawText,
    'invalidValue': repair.invalidValue,
    'errors': [
      for (final error in repair.errors)
        <String, Object?>{'path': error.path, 'message': error.message},
    ],
    'targetFormKeys': repair.targetFormKeys.toList(growable: false)..sort(),
  };
}

WordComponentRepair? _wordComponentRepairFromJson(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final json = raw.cast<String, Object?>();
  WordGenerationComponent? component;
  final componentName = _stringOrNull(json['component']);
  for (final candidate in WordGenerationComponent.values) {
    if (candidate.name == componentName) {
      component = candidate;
      break;
    }
  }
  final invalidRawText = _stringOrNull(json['invalidRawText']);
  final invalidValue = _stringKeyedMap(json['invalidValue']);
  final rawErrors = json['errors'];
  final targetFormKeys = _strictStringList(json['targetFormKeys']);
  if (component == null ||
      invalidRawText == null ||
      (json['invalidValue'] != null && invalidValue == null) ||
      rawErrors is! List ||
      targetFormKeys == null) {
    return null;
  }
  final errors = <LearningValidationError>[];
  for (final entry in rawErrors) {
    if (entry is! Map) {
      return null;
    }
    final error = entry.cast<String, Object?>();
    final path = _stringOrNull(error['path']);
    final message = _stringOrNull(error['message']);
    if (path == null || message == null) {
      return null;
    }
    errors.add(LearningValidationError(path: path, message: message));
  }
  return WordComponentRepair(
    component: component,
    invalidRawText: invalidRawText,
    invalidValue: invalidValue,
    errors: List.unmodifiable(errors),
    targetFormKeys: targetFormKeys.toSet(),
  );
}

List<WordComponentRepair> _wordComponentRepairsFromJson(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  return List.unmodifiable(
    raw.map(_wordComponentRepairFromJson).whereType<WordComponentRepair>(),
  );
}

Map<WordGenerationComponent, int> _componentRepairResumeCountsFromJson(
  Object? raw,
) {
  if (raw is! Map) {
    return const {};
  }
  final counts = <WordGenerationComponent, int>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final value = entry.value;
    if (key is! String || value is! int || value <= 0) {
      continue;
    }
    for (final component in WordGenerationComponent.values) {
      if (component.name == key) {
        counts[component] = value;
        break;
      }
    }
  }
  return Map.unmodifiable(counts);
}

Map<WordGenerationComponent, int> _componentNetworkRetryCountsFromJson(
  Object? raw,
) => _componentRepairResumeCountsFromJson(raw);

Map<String, Object?> _questionDraftToJson(ChunkQuestionDraft question) {
  return <String, Object?>{
    'type': question.type.jsonValue,
    'stem': question.stem,
    'options': question.type == LearningQuestionType.choice
        ? question.options
        : null,
    'answers': question.answers,
    'explanation': question.explanation,
    'caseSensitive': question.type == LearningQuestionType.choice
        ? null
        : question.caseSensitive,
    'formKey': question.formKey,
  };
}

ChunkQuestionDraft? _questionDraftFromJson(Object? raw) {
  if (raw is! Map) {
    return null;
  }
  final json = raw.cast<String, Object?>();
  final type = _questionTypeFromJsonValue(_stringOrNull(json['type']));
  final stem = _stringOrNull(json['stem']);
  final options = _optionalStringList(json['options']);
  final answers = _strictStringList(json['answers']);
  final explanationRaw = json['explanation'];
  final caseSensitiveRaw = json['caseSensitive'];
  final formKeyRaw = json['formKey'];
  if (type == null ||
      stem == null ||
      options == null ||
      answers == null ||
      !_isOptionalString(explanationRaw) ||
      !_isOptionalBool(caseSensitiveRaw) ||
      !_isOptionalString(formKeyRaw)) {
    return null;
  }
  return ChunkQuestionDraft(
    type: type,
    stem: stem,
    options: options,
    answers: answers,
    explanation: _stringOrNull(explanationRaw),
    caseSensitive: caseSensitiveRaw is bool ? caseSensitiveRaw : false,
    formKey: _stringOrNull(formKeyRaw),
  );
}

List<ChunkQuestionDraft> _questionDraftsFromJson(Object? raw) {
  if (raw is! List) {
    return const [];
  }
  return List.unmodifiable(
    raw.map(_questionDraftFromJson).whereType<ChunkQuestionDraft>(),
  );
}

LearningQuestionType? _questionTypeFromJsonValue(Object? value) {
  if (value is! String) {
    return null;
  }
  for (final type in LearningQuestionType.values) {
    if (type.jsonValue == value) {
      return type;
    }
  }
  return null;
}

Map<String, Object?> _repairCheckpointToJson(ChunkRepairCheckpoint repair) {
  return <String, Object?>{
    'target': repair.target.name,
    'invalidRawText': repair.invalidRawText,
    'invalidValue': repair.invalidValue,
    'errors': [
      for (final error in repair.errors)
        <String, Object?>{'path': error.path, 'message': error.message},
    ],
    'currentWord': repair.currentWord == null
        ? null
        : _chunkWordToJson(repair.currentWord!),
    'requireSingleWord': repair.requireSingleWord,
  };
}

ChunkRepairCheckpoint? _repairCheckpointFromJson(Map<String, Object?> json) {
  final targetName = _stringOrNull(json['target']);
  ChunkRepairTarget? target;
  for (final candidate in ChunkRepairTarget.values) {
    if (candidate.name == targetName) {
      target = candidate;
      break;
    }
  }
  final invalidRawText = _stringOrNull(json['invalidRawText']);
  final invalidValue = _stringKeyedMap(json['invalidValue']);
  final rawErrors = json['errors'];
  final currentWordRaw = json['currentWord'];
  final requireSingleWordRaw = json['requireSingleWord'];
  if (target == null ||
      invalidRawText == null ||
      (json['invalidValue'] != null && invalidValue == null) ||
      rawErrors is! List ||
      (currentWordRaw != null && currentWordRaw is! Map) ||
      !_isOptionalBool(requireSingleWordRaw)) {
    return null;
  }

  final errors = <LearningValidationError>[];
  for (final entry in rawErrors) {
    if (entry is! Map) {
      return null;
    }
    final error = entry.cast<String, Object?>();
    final path = _stringOrNull(error['path']);
    final message = _stringOrNull(error['message']);
    if (path == null || message == null) {
      return null;
    }
    errors.add(LearningValidationError(path: path, message: message));
  }

  ChunkWordDraft? currentWord;
  if (currentWordRaw is Map) {
    currentWord = _chunkWordFromJson(currentWordRaw.cast<String, Object?>());
    if (currentWord == null) {
      return null;
    }
  }
  return ChunkRepairCheckpoint(
    target: target,
    invalidRawText: invalidRawText,
    invalidValue: invalidValue,
    errors: List.unmodifiable(errors),
    currentWord: currentWord,
    requireSingleWord: requireSingleWordRaw is bool
        ? requireSingleWordRaw
        : false,
  );
}

Map<String, Object?> _generationFailureToJson(GenerationFailure failure) {
  return <String, Object?>{
    'kind': failure.kind.name,
    'category': failure.category.name,
    'action': failure.action.name,
    'stage': failure.stage.name,
    'chunkIndex': failure.chunkIndex,
    'requestDefinitelyNotSent': failure.requestDefinitelyNotSent,
    'callCategory': failure.callCategory?.name,
    'issues': [
      for (final issue in failure.issues)
        <String, Object?>{'path': issue.path, 'message': issue.message},
    ],
  };
}

GenerationFailure _generationFailureFromJson(Map<String, Object?> json) {
  return GenerationFailure(
    kind: LearningGenerationFailureKind.values.byName(json['kind'] as String),
    category: GenerationFailureCategory.values.byName(
      json['category'] as String,
    ),
    action: GenerationFailureAction.values.byName(json['action'] as String),
    stage: LearningGenerationStage.values.byName(json['stage'] as String),
    chunkIndex: json['chunkIndex'] as int?,
    requestDefinitelyNotSent:
        json['requestDefinitelyNotSent'] as bool? ?? false,
    callCategory: _callCategoryFromName(json['callCategory']),
    issues: (json['issues'] as List? ?? const [])
        .map(
          (raw) => LearningValidationError(
            path: (raw as Map)['path'] as String,
            message: raw['message'] as String,
          ),
        )
        .toList(growable: false),
  );
}

GenerationCallCategory? _callCategoryFromName(Object? value) {
  if (value is! String) {
    return null;
  }
  for (final category in GenerationCallCategory.values) {
    if (category.name == value) {
      return category;
    }
  }
  return null;
}

Map<String, Object?> _chunkWordToJson(ChunkWordDraft word) {
  return <String, Object?>{
    'headword': word.headword,
    'reading': word.reading,
    'partOfSpeech': word.partOfSpeech,
    'definitions': word.definitions,
    'examples': word.examples
        .map((example) => _exampleToJson(example))
        .toList(growable: false),
    'senseKey': word.senseKey,
    'forms': word.forms
        .map((form) => _formToJson(form))
        .toList(growable: false),
    'questions': word.questions
        .map((question) => _questionDraftToJson(question))
        .toList(growable: false),
  };
}

ChunkWordDraft? _chunkWordFromJson(Map<String, Object?> json) {
  final headword = _stringOrNull(json['headword']);
  final senseKey = _stringOrNull(json['senseKey']);
  final definitions = _strictStringList(json['definitions']);
  final rawForms = json['forms'];
  final rawQuestions = json['questions'];
  final rawExamples = json['examples'];
  final readingRaw = json['reading'];
  final partOfSpeechRaw = json['partOfSpeech'];
  if (headword == null ||
      senseKey == null ||
      definitions == null ||
      rawForms is! List ||
      rawQuestions is! List ||
      !_isOptionalString(readingRaw) ||
      !_isOptionalString(partOfSpeechRaw) ||
      (rawExamples != null && rawExamples is! List)) {
    return null;
  }
  return ChunkWordDraft(
    headword: headword,
    definitions: definitions,
    senseKey: senseKey,
    forms: rawForms
        .map(_formFromJson)
        .whereType<LearningForm>()
        .toList(growable: false),
    questions: _questionDraftsFromJson(rawQuestions),
    reading: _stringOrNull(readingRaw),
    partOfSpeech: _stringOrNull(partOfSpeechRaw),
    examples: _examplesFromJson(rawExamples),
  );
}

/// Builds the confirmation draft from a persisted task snapshot and its
/// validated file.
///
/// Only fixed, privacy-safe skip metadata is copied into the draft; raw
/// repair context remains in the encrypted task snapshot.
LearningGenerationDraft draftFromSnapshot(
  LearningGenerationTaskSnapshot snapshot,
  LearningContentFile file,
) {
  final completed = [...snapshot.completedChunks]
    ..sort((left, right) => left.index.compareTo(right.index));
  return LearningGenerationDraft(
    source: snapshot.source!,
    chunks: snapshot.chunks,
    reviewedChunks: completed
        .map((chunk) => chunk.draft)
        .toList(growable: false),
    file: file,
    notices: snapshot.notices,
    wordChunkIndex: snapshot.wordChunkIndex,
    reviewChangedCount: snapshot.reviewChangedCount,
    skippedWords: snapshot.skippedWords,
    skippedChunks: snapshot.skippedChunks,
  );
}
