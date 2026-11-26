import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/diagnostics/performance_tracker.dart';

import 'package:uuid/uuid.dart';

import 'word_re_review_service.dart';
import '../../../core/io/device_file_gateway.dart';
import '../../local_ai/domain/llm_provider_models.dart';
import '../../local_ai/domain/space_id.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/content_codec.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import '../background/learning_generation_task_store.dart';
import '../data/learning_generation_service.dart';
import '../data/learning_material_generator.dart';
import '../domain/generated_pack_editor.dart';
import '../domain/generated_pack_import_summary.dart';
import '../domain/generated_pack_review_diff.dart';
import '../domain/generation_call_counts.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/learning_generation_draft.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_models.dart';
import '../domain/reviewed_chunk_draft.dart';

/// User-visible phase of the generation flow.
enum LearningGenerationPhase {
  idle,
  checkingConfiguration,
  pickingFile,
  awaitingConsent,
  extracting,
  generating,
  reviewing,
  merging,
  validating,
  ready,
  awaitingImportConflicts,
  importing,
  success,
  failed,
  cancelled,
}

/// Immutable snapshot of the generation flow shown to the UI.
class LearningGenerationState {
  const LearningGenerationState({
    this.phase = LearningGenerationPhase.idle,
    this.source,
    this.draft,
    this.validationIssues = const [],
    this.failure,
    this.completedChunks = 0,
    this.totalChunks = 0,
    this.failedChunkIndex,
    this.reviewChangedCount = 0,
    this.conflictPreview,
    this.conflictChoices = const {},
    this.busy = false,
    this.reviewDiffs = const [],
    this.draftFailure,
    this.importSummary,
    this.importConflictChoices = const {},
    this.draftRestoredFromBackup = false,
  });

  final LearningGenerationPhase phase;
  final ExtractedLearningMaterial? source;
  final LearningGenerationDraft? draft;

  /// Validation errors from the last [LearningGenerationController.validateDraft]
  /// run. A draft with issues stays editable but cannot be imported.
  final List<LearningValidationError> validationIssues;

  /// Safe failure kind of the last failed run; null otherwise.
  final LearningGenerationFailureKind? failure;
  final int completedChunks;
  final int totalChunks;
  final int? failedChunkIndex;
  final int reviewChangedCount;

  /// Import preview while the user resolves pack conflicts. Populated by the
  /// import flow (task 11); [canImport] also gates on it.
  final ContentImportPreview? conflictPreview;
  final Map<String, PackConflictChoice> conflictChoices;
  final bool busy;

  /// Per-word differences between initial generation and automatic review.
  /// [reviewChangedCount] is derived from these entries.
  final List<WordReviewDiff> reviewDiffs;

  /// Safe failure kind of the last failed draft operation (currently the
  /// per-word re-review). Cleared only by the next successful operation.
  final LearningGenerationFailureKind? draftFailure;

  /// Result snapshot captured when the import committed, before the phase
  /// becomes [LearningGenerationPhase.success]. Shown by the success screen.
  final GeneratedPackImportSummary? importSummary;

  /// Conflict resolutions captured at import success so the success screen
  /// can summarize how conflicts were handled. Empty without conflicts.
  final Map<String, PackConflictChoice> importConflictChoices;

  /// True when the encrypted work draft was corrupt and the restore fell
  /// back to the last valid snapshot version; the confirm page surfaces it.
  final bool draftRestoredFromBackup;

  bool get canImport =>
      draft != null &&
      validationIssues.isEmpty &&
      !busy &&
      (phase == LearningGenerationPhase.ready ||
          (phase == LearningGenerationPhase.awaitingImportConflicts &&
              conflictPreview != null &&
              // Completeness is keyed to the actual conflict pack IDs, not
              // just the choice count, so stale or unknown keys cannot make
              // an unresolved import look ready.
              conflictChoices.keys.toSet().containsAll(
                conflictPreview!.conflicts.map((conflict) => conflict.pack.id),
              )));

  LearningGenerationState copyWith({
    LearningGenerationPhase? phase,
    ExtractedLearningMaterial? source,
    LearningGenerationDraft? draft,
    List<LearningValidationError>? validationIssues,
    LearningGenerationFailureKind? failure,
    bool clearFailure = false,
    int? completedChunks,
    int? totalChunks,
    int? failedChunkIndex,
    bool clearFailedChunkIndex = false,
    int? reviewChangedCount,
    ContentImportPreview? conflictPreview,
    bool clearConflictPreview = false,
    Map<String, PackConflictChoice>? conflictChoices,
    bool? busy,
    List<WordReviewDiff>? reviewDiffs,
    LearningGenerationFailureKind? draftFailure,
    bool clearDraftFailure = false,
    GeneratedPackImportSummary? importSummary,
    bool clearImportSummary = false,
    Map<String, PackConflictChoice>? importConflictChoices,

    /// Only pass this when the restore outcome changes; leaving it null
    /// preserves the corrupt-backup flag across validation and edits so the
    /// confirm page can render the notice from the real restore path.
    bool? draftRestoredFromBackup,
  }) {
    return LearningGenerationState(
      phase: phase ?? this.phase,
      source: source ?? this.source,
      draft: draft ?? this.draft,
      validationIssues: validationIssues ?? this.validationIssues,
      failure: clearFailure ? null : (failure ?? this.failure),
      completedChunks: completedChunks ?? this.completedChunks,
      totalChunks: totalChunks ?? this.totalChunks,
      failedChunkIndex: clearFailedChunkIndex
          ? null
          : (failedChunkIndex ?? this.failedChunkIndex),
      reviewChangedCount: reviewChangedCount ?? this.reviewChangedCount,
      conflictPreview: clearConflictPreview
          ? null
          : (conflictPreview ?? this.conflictPreview),
      conflictChoices: conflictChoices ?? this.conflictChoices,
      busy: busy ?? this.busy,
      reviewDiffs: reviewDiffs ?? this.reviewDiffs,
      draftFailure: clearDraftFailure
          ? null
          : (draftFailure ?? this.draftFailure),
      importSummary: clearImportSummary
          ? null
          : (importSummary ?? this.importSummary),
      importConflictChoices:
          importConflictChoices ?? this.importConflictChoices,
      draftRestoredFromBackup:
          draftRestoredFromBackup ?? this.draftRestoredFromBackup,
    );
  }
}

/// Drives the end-to-end generation flow and keeps the editable draft.
///
/// The [CancelToken] is controller-private state: the UI only calls [cancel].
class LearningGenerationController
    extends StateNotifier<LearningGenerationState> {
  LearningGenerationController({
    required this.service,
    required this.library,
    required this.onLibraryChanged,
    this.taskStore,
    this.flushDraftBeforeDiscard,
    this.prepareImportPersistence,
    this.cleanupImportedTask,
    this.uuid = const Uuid(),
    this._onTrace,
    WordReReviewService? reReviewService,
  }) : _reReviewService =
           reReviewService ?? WordReReviewService(generator: service.generator),
       super(const LearningGenerationState());

  static const GeneratedPackEditor _editor = GeneratedPackEditor();

  final LearningGenerationService service;
  final LearningLibraryRepository library;

  /// Persists task-level model call counts when the controller is attached to
  /// an active background-generation task.
  final LearningGenerationTaskStore? taskStore;

  /// Persists pending edits before leaving the foreground generation flow.
  final Future<void> Function()? flushDraftBeforeDiscard;

  /// Persists required draft/task state before content is committed.
  final Future<bool> Function()? prepareImportPersistence;

  /// Runs task cleanup after content has already been committed.
  final Future<void> Function()? cleanupImportedTask;

  /// UUID source for newly added questions.
  final Uuid uuid;
  final FutureOr<void> Function() onLibraryChanged;
  final PerformanceTraceStarter? _onTrace;
  final WordReReviewService _reReviewService;

  CancelToken? _cancelToken;
  int _runId = 0;

  /// Runs the full pipeline for [file]. No-op while another run is busy.
  ///
  /// [language] is the catalog language selected by the user. When null, the
  /// legacy model-detected language path remains available to callers/tests.
  Future<void> start(
    PickedDeviceFile file, {
    LearningLanguage? language,
  }) async {
    if (state.busy) {
      return;
    }
    final token = CancelToken();
    final runId = ++_runId;
    _cancelToken = token;
    state = LearningGenerationState(
      phase: LearningGenerationPhase.extracting,
      busy: true,
    );

    final LearningGenerationDraft draft;
    try {
      draft = await service.generate(
        file: file,
        space: SpaceId.guest(),
        language: language,
        onProgress: (progress) => _onProgress(progress, runId),
        cancelToken: token,
      );
    } on LearningGenerationException catch (error) {
      _handleRunFailure(error.kind, token, runId);
      return;
    } on LlmException catch (error) {
      _handleRunFailure(_mapLlmFailure(error.kind), token, runId);
      return;
    } on Exception {
      _handleRunFailure(LearningGenerationFailureKind.unknown, token, runId);
      return;
    }

    if (runId != _runId) {
      return;
    }
    if (token.isCancelled) {
      _setCancelled();
      return;
    }
    if (draft.hasFailedChunk) {
      state = state.copyWith(
        phase: LearningGenerationPhase.failed,
        draft: draft,
        source: draft.source,
        failure: draft.failureKind ?? LearningGenerationFailureKind.unknown,
        completedChunks: draft.reviewedChunks.length,
        totalChunks: draft.chunks.length,
        failedChunkIndex: draft.failedChunkIndex,
        reviewChangedCount: draft.reviewChangedCount,
        busy: false,
      );
      _cancelToken = null;
      return;
    }
    _applyDraft(draft, phase: LearningGenerationPhase.ready);
  }

  /// Cancels the current run, if any. The pipeline throws a safe cancelled
  /// failure at its next checkpoint; the UI state flips to [cancelled].
  ///
  /// No-op when no run is busy, so a stale token can never be cancelled after
  /// the run already finished and poison a later retry.
  void cancel() {
    if (!state.busy) {
      return;
    }
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel();
    }
  }

  /// Drops all in-memory generation context when the user leaves the flow.
  Future<void> discard() async {
    final flush = flushDraftBeforeDiscard;
    if (flush != null) {
      await flush();
    }
    _runId++;
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel();
    }
    _cancelToken = null;
    state = const LearningGenerationState();
  }

  /// Flushes the encrypted persisted draft without leaving the flow.
  ///
  /// The confirm page calls this before navigation so the user never loses
  /// edits; failures propagate to the caller and must be surfaced.
  Future<void> flushDraft() async {
    final flush = flushDraftBeforeDiscard;
    if (flush != null) {
      await flush();
    }
  }

  /// Clears the visible draft failure after the user acknowledges it or a new
  /// operation succeeds.
  void clearDraftFailure() {
    state = state.copyWith(clearDraftFailure: true);
  }

  /// Restores a foreground-ready draft assembled from an encrypted task.
  ///
  /// Existing in-memory generation work is discarded, then the file is
  /// revalidated through the same v3 codec used by live generation.
  void restoreDraft(
    LearningGenerationDraft draft, {
    Map<String, PackConflictChoice> conflictChoices = const {},
    bool draftRestoredFromBackup = false,
  }) {
    _runId++;
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel();
    }
    _cancelToken = null;
    final reviewDiffs = buildGeneratedPackReviewDiff(
      reviewedChunks: draft.reviewedChunks,
      mergedFile: draft.file,
    );
    state = LearningGenerationState(
      phase: LearningGenerationPhase.ready,
      draft: draft,
      source: draft.source,
      completedChunks: draft.reviewedChunks.length,
      totalChunks: draft.chunks.length,
      reviewChangedCount: reviewDiffs.length,
      reviewDiffs: reviewDiffs,
      conflictChoices: Map<String, PackConflictChoice>.from(conflictChoices),
      draftRestoredFromBackup: draftRestoredFromBackup,
    );
    validateDraft();
  }

  /// Applies the validated draft through the library import flow.
  ///
  /// A fresh run previews first: without conflicts the file is applied with an
  /// empty choice set; with conflicts the flow parks in
  /// [LearningGenerationPhase.awaitingImportConflicts] until every pack has a
  /// choice. Failures keep the draft and record a safe error without leaving a
  /// partial pack behind.
  Future<void> confirmImport() async {
    if (!state.canImport) {
      return;
    }
    final draft = state.draft!;
    final trace = _onTrace?.call('generationConfirm', const {});
    final runId = ++_runId;
    final fromConflicts =
        state.phase == LearningGenerationPhase.awaitingImportConflicts;
    state = state.copyWith(
      phase: LearningGenerationPhase.importing,
      clearFailure: true,
      busy: true,
    );

    try {
      var preview = state.conflictPreview;
      if (!fromConflicts || preview == null) {
        preview = await library.previewContentImport(draft.file);
      }
      if (runId != _runId) {
        return;
      }
      final resolved = preview;
      if (!fromConflicts && resolved.conflicts.isNotEmpty) {
        trace?.finish();
        state = state.copyWith(
          phase: LearningGenerationPhase.awaitingImportConflicts,
          conflictPreview: resolved,
          conflictChoices: state.conflictChoices,
          busy: false,
        );
        return;
      }
      final prepare = prepareImportPersistence;
      if (prepare != null) {
        try {
          if (!await prepare()) {
            trace?.cancel();
            _handleImportFailure(LearningGenerationFailureKind.unknown, runId);
            return;
          }
        } catch (_) {
          trace?.cancel();
          _handleImportFailure(LearningGenerationFailureKind.unknown, runId);
          return;
        }
      }
      if (runId != _runId) {
        return;
      }
      await library.applyContentImport(
        ContentImportPlan.fromPreview(
          resolved,
          choices: fromConflicts
              ? state.conflictChoices
              : const <String, PackConflictChoice>{},
        ),
      );
      await onLibraryChanged();
      if (runId != _runId) {
        return;
      }
      final sanitized = draft.withoutRawMaterial();
      // Capture the result snapshot and conflict resolutions before the
      // foreground phase becomes success; the success screen reads them and
      // the draft stays until the user leaves that screen.
      final plan = await library.currentPlan();
      if (runId != _runId) {
        return;
      }
      final pack = draft.file.packs.isEmpty ? null : draft.file.packs.first;
      final resolvedConflicts = fromConflicts
          ? Map<String, PackConflictChoice>.from(state.conflictChoices)
          : const <String, PackConflictChoice>{};
      final skippedPackIds = <String>{
        for (final entry in resolvedConflicts.entries)
          if (entry.value == PackConflictChoice.skip) entry.key,
      };
      final summary = pack == null
          ? null
          : GeneratedPackImportSummary.fromPack(
              pack,
              plan,
              skippedPackIds: skippedPackIds,
            );
      state = state.copyWith(
        phase: LearningGenerationPhase.success,
        draft: sanitized,
        source: sanitized.source,
        clearConflictPreview: true,
        conflictChoices: const {},
        importSummary: summary,
        importConflictChoices: resolvedConflicts,
        clearFailure: true,
        busy: false,
      );
      trace?.finish(
        context: {
          'wordCountBucket': bucketQuantity(
            draft.file.packs.fold(
              0,
              (total, pack) => total + pack.words.length,
            ),
          ),
        },
      );
      // Imported-task cleanup is deferred to [leaveSuccess]: the success
      // screen keeps the draft and task data until the user leaves it.
    } on LearningGenerationException catch (error) {
      trace?.cancel();
      _handleImportFailure(error.kind, runId);
    } on Exception {
      trace?.cancel();
      _handleImportFailure(LearningGenerationFailureKind.importFailed, runId);
    }
  }

  /// Explicitly leaves the success screen.
  ///
  /// The imported task cleanup runs here — and only here — so the draft and
  /// task data survive until the user has finished with the success screen.
  Future<void> leaveSuccess() async {
    final cleanup = cleanupImportedTask;
    if (cleanup != null) {
      try {
        await cleanup();
      } catch (_) {
        // The content commit is already authoritative. Cleanup failures must
        // not trap the user on the success screen.
      }
    }
    await discard();
  }

  /// Records the user's choice for one conflicting pack.
  void chooseImportConflict(String packId, PackConflictChoice choice) {
    if (state.phase != LearningGenerationPhase.awaitingImportConflicts) {
      return;
    }
    state = state.copyWith(
      conflictChoices: {...state.conflictChoices, packId: choice},
    );
  }

  /// Returns to the editable draft when the conflict sheet is dismissed.
  void dismissImportConflicts() {
    if (state.phase != LearningGenerationPhase.awaitingImportConflicts) {
      return;
    }
    state = state.copyWith(
      phase: LearningGenerationPhase.ready,
      clearConflictPreview: true,
      conflictChoices: const {},
      busy: false,
    );
  }

  /// Recovers an import failure into an importable state.
  ///
  /// The ready draft, conflict preview and conflict choices are preserved so
  /// the user can adjust choices and retry the import without regenerating.
  /// `failed` stays reserved for terminal generation failures.
  void _handleImportFailure(LearningGenerationFailureKind kind, int runId) {
    if (runId != _runId) {
      return;
    }
    final preview = state.conflictPreview;
    state = state.copyWith(
      phase: preview != null
          ? LearningGenerationPhase.awaitingImportConflicts
          : LearningGenerationPhase.ready,
      failure: kind,
      busy: false,
    );
  }

  /// Retries the failed chunk of the current draft and re-merges the pack.
  Future<void> retryFailedChunk() async {
    final draft = state.draft;
    if (state.busy || draft == null || !draft.hasFailedChunk) {
      return;
    }
    final token = CancelToken();
    final runId = ++_runId;
    _cancelToken = token;
    state = state.copyWith(
      phase: LearningGenerationPhase.generating,
      clearFailure: true,
      busy: true,
    );

    final LearningGenerationDraft updated;
    try {
      updated = await service.retryFailedChunk(
        draft: draft,
        onProgress: (progress) => _onProgress(progress, runId),
        cancelToken: token,
      );
    } on LearningGenerationException catch (error) {
      _handleRunFailure(error.kind, token, runId);
      return;
    } on LlmException catch (error) {
      _handleRunFailure(_mapLlmFailure(error.kind), token, runId);
      return;
    } on Exception {
      _handleRunFailure(LearningGenerationFailureKind.unknown, token, runId);
      return;
    }

    if (runId != _runId) {
      return;
    }
    if (token.isCancelled) {
      _setCancelled();
      return;
    }
    _applyDraft(updated, phase: LearningGenerationPhase.ready);
  }

  void updatePackMetadata({
    String? title,
    String? description,
    LearningLanguage? language,
    String? sourceFileName,
  }) {
    _editFile(
      (file) => _editor.updatePack(
        file,
        title: title,
        description: description,
        language: language,
        sourceFileName: sourceFileName,
      ),
    );
  }

  void updateWord(int wordIndex, LearningWord word) {
    _editFile((file) => _editor.updateWord(file, wordIndex, word));
  }

  void deleteWord(int wordIndex) {
    _editFile((file) => _editor.deleteWord(file, wordIndex));
  }

  void updateQuestion(
    int wordIndex,
    int questionIndex,
    LearningQuestion question,
  ) {
    _editFile(
      (file) =>
          _editor.updateQuestion(file, wordIndex, questionIndex, question),
    );
  }

  void addQuestion(int wordIndex, LearningQuestion question) {
    _editFile((file) {
      final resolved = question.id.isEmpty
          ? _withQuestionId(question, uuid.v4())
          : question;
      return _editor.addQuestion(file, wordIndex, resolved);
    });
  }

  void deleteQuestion(int wordIndex, int questionIndex) {
    _editFile((file) => _editor.deleteQuestion(file, wordIndex, questionIndex));
  }

  /// Re-runs the model review for one word using its source chunk.
  ///
  /// Only the reviewed word is replaced; every manual edit stays untouched.
  /// The draft stays editable when the review fails.
  Future<void> reReviewWord(int wordIndex) async {
    final draft = state.draft;
    if (draft == null || state.busy) {
      return;
    }
    final words = draft.file.packs.single.words;
    _requireIndex(wordIndex, words.length, 'wordIndex');
    final word = words[wordIndex];
    final chunkIndex = draft.wordChunkIndex[word.id];
    if (chunkIndex == null ||
        chunkIndex < 0 ||
        chunkIndex >= draft.chunks.length) {
      // No source chunk recorded for this word; re-review is unavailable.
      return;
    }
    final token = CancelToken();
    final runId = ++_runId;
    _cancelToken = token;
    final before = _toChunkWordDraft(word);
    state = state.copyWith(
      phase: LearningGenerationPhase.reviewing,
      clearFailure: true,
      busy: true,
    );

    final WordReReviewOutcome outcome;
    var reviewCalls = const GenerationCallCounts();
    var primaryCalls = 0;
    try {
      outcome = await _reReviewService.reReview(
        chunk: draft.chunks[chunkIndex],
        word: before,
        cancelToken: token,
        onCall: (kind) {
          if (kind == StructuredLlmCallKind.jsonOnlyFallback ||
              kind == StructuredLlmCallKind.toolCallFallback ||
              kind == StructuredLlmCallKind.jsonObjectFallback) {
            reviewCalls = reviewCalls.increment(
              GenerationCallCategory.compatibilityFallback,
            );
            return;
          }
          primaryCalls++;
          reviewCalls = reviewCalls.increment(
            primaryCalls == 1
                ? GenerationCallCategory.manualWordReview
                : GenerationCallCategory.reviewRepair,
          );
        },
      );
      await _persistModelCallCounts(reviewCalls);
    } on LearningGenerationException catch (error) {
      await _persistModelCallCounts(reviewCalls);
      _handleReReviewFailure(error.kind, token, runId);
      return;
    } on LlmException catch (error) {
      await _persistModelCallCounts(reviewCalls);
      _handleReReviewFailure(_mapLlmFailure(error.kind), token, runId);
      return;
    }
    if (runId != _runId) {
      return;
    }
    if (token.isCancelled) {
      _handleReReviewFailure(
        LearningGenerationFailureKind.cancelled,
        token,
        runId,
      );
      return;
    }

    _cancelToken = null;
    final correctionWarning = outcome.correctionFormatFailure
        ? LearningGenerationFailureKind.schemaInvalid
        : null;
    state = state.copyWith(
      phase: LearningGenerationPhase.ready,
      clearDraftFailure: correctionWarning == null,
      draftFailure: correctionWarning,
      busy: false,
    );
    if (!identical(outcome.word, before)) {
      _applyReReviewedWord(
        draft: draft,
        wordIndex: wordIndex,
        chunkIndex: chunkIndex,
        before: before,
        after: outcome.word,
        updatedWord: _fromChunkWordDraft(word, outcome.word),
      );
    }
  }

  /// Applies one corrected word while keeping every other draft edit intact.
  ///
  /// The matching reviewed-chunk pair stores the local before/after words so
  /// the existing diff builder derives metadata from those two assemblies.
  void _applyReReviewedWord({
    required LearningGenerationDraft draft,
    required int wordIndex,
    required int chunkIndex,
    required ChunkWordDraft before,
    required ChunkWordDraft after,
    required LearningWord updatedWord,
  }) {
    var reviewedChunks = List<ReviewedChunkDraft>.from(draft.reviewedChunks);
    var match = reviewedChunks.indexWhere(
      (chunk) =>
          _containsHeadword(chunk.initial.words, before.headword) ||
          _containsHeadword(chunk.reviewed.words, before.headword),
    );
    if (match < 0 && chunkIndex < reviewedChunks.length) {
      match = chunkIndex;
    }
    if (match >= 0) {
      final pair = reviewedChunks[match];
      reviewedChunks[match] = ReviewedChunkDraft(
        initial: _replaceDraftWord(pair.initial, before.headword, before),
        reviewed: _replaceDraftWord(pair.reviewed, before.headword, after),
      );
    } else {
      reviewedChunks.add(
        ReviewedChunkDraft(
          initial: ChunkDraft(
            title: draft.file.packs.first.title,
            description: draft.file.packs.first.description ?? '',
            language: draft.file.packs.first.language,
            words: [before],
          ),
          reviewed: ChunkDraft(
            title: draft.file.packs.first.title,
            description: draft.file.packs.first.description ?? '',
            language: draft.file.packs.first.language,
            words: [after],
          ),
        ),
      );
    }

    final file = _editor.updateWord(draft.file, wordIndex, updatedWord);
    final diffs = buildGeneratedPackReviewDiff(
      reviewedChunks: reviewedChunks,
      mergedFile: file,
    );
    final updatedDraft = LearningGenerationDraft(
      source: draft.source,
      chunks: draft.chunks,
      reviewedChunks: reviewedChunks,
      file: file,
      notices: draft.notices,
      wordChunkIndex: draft.wordChunkIndex,
      reviewChangedCount: diffs.length,
      failedChunkIndex: draft.failedChunkIndex,
      failureKind: draft.failureKind,
      skippedWords: draft.skippedWords,
      skippedChunks: draft.skippedChunks,
    );
    state = state.copyWith(
      draft: updatedDraft,
      reviewChangedCount: diffs.length,
      reviewDiffs: diffs,
    );
    validateDraft();
  }

  static bool _containsHeadword(List<ChunkWordDraft> words, String headword) {
    return words.any((word) => word.headword == headword);
  }

  static ChunkDraft _replaceDraftWord(
    ChunkDraft draft,
    String headword,
    ChunkWordDraft replacement,
  ) {
    return ChunkDraft(
      title: draft.title,
      description: draft.description,
      language: draft.language,
      words: [
        for (final word in draft.words)
          word.headword == headword ? replacement : word,
      ],
    );
  }

  Future<void> _persistModelCallCounts(GenerationCallCounts additions) async {
    final store = taskStore;
    if (store == null || additions.total == 0) {
      return;
    }
    try {
      final snapshot = await store.readSnapshot();
      if (snapshot == null) {
        return;
      }
      var counts = snapshot.callCounts;
      for (final category in GenerationCallCategory.values) {
        for (var index = 0; index < additions.countFor(category); index++) {
          counts = counts.increment(category);
        }
      }
      await store.writeSnapshot(snapshot.copyWith(callCounts: counts));
    } catch (_) {
      // A count write failure must not discard an otherwise usable re-review.
    }
  }

  /// Source chunk text that produced [wordId]; null when unavailable.
  String? sourceExcerptForWord(String wordId) {
    final draft = state.draft;
    if (draft == null) {
      return null;
    }
    final chunkIndex = draft.wordChunkIndex[wordId];
    if (chunkIndex == null ||
        chunkIndex < 0 ||
        chunkIndex >= draft.chunks.length) {
      return null;
    }
    return draft.chunks[chunkIndex].text;
  }

  /// Re-validates the current draft through the full v3 codec.
  ///
  /// Failures are stored in [LearningGenerationState.validationIssues] and the
  /// draft stays editable; a valid draft is replaced by the decoded file so
  /// content hashes stay current.
  List<LearningValidationError> validateDraft() {
    final draft = state.draft;
    if (draft == null) {
      state = state.copyWith(validationIssues: const []);
      return const [];
    }
    try {
      final encoded = encodeLearningContent(draft.file);
      final decoded = decodeLearningContent(encoded);
      state = state.copyWith(
        draft: draft.copyWith(file: decoded),
        validationIssues: const [],
      );
      return const [];
    } on LearningFormatException catch (error) {
      final issues = List<LearningValidationError>.unmodifiable(error.errors);
      state = state.copyWith(validationIssues: issues);
      return issues;
    }
  }

  // --- internals ---

  void _applyDraft(
    LearningGenerationDraft draft, {
    required LearningGenerationPhase phase,
  }) {
    _cancelToken = null;
    final reviewDiffs = buildGeneratedPackReviewDiff(
      reviewedChunks: draft.reviewedChunks,
      mergedFile: draft.file,
    );
    state = state.copyWith(
      phase: phase,
      draft: draft,
      source: draft.source,
      validationIssues: const [],
      clearFailure: true,
      completedChunks: draft.reviewedChunks.length,
      totalChunks: draft.chunks.length,
      failedChunkIndex: draft.failedChunkIndex,
      clearFailedChunkIndex: draft.failedChunkIndex == null,
      reviewChangedCount: reviewDiffs.length,
      reviewDiffs: reviewDiffs,
      clearDraftFailure: true,
      busy: false,
    );
    validateDraft();
  }

  void _onProgress(LearningGenerationProgress progress, int runId) {
    if (runId != _runId) {
      return;
    }
    state = state.copyWith(
      phase: _phaseForStage(progress.stage),
      completedChunks: progress.completedChunks,
      totalChunks: progress.totalChunks,
      busy: true,
    );
  }

  void _handleRunFailure(
    LearningGenerationFailureKind kind,
    CancelToken token,
    int runId,
  ) {
    if (runId != _runId) {
      return;
    }
    _cancelToken = null;
    if (kind == LearningGenerationFailureKind.cancelled || token.isCancelled) {
      _setCancelled();
      return;
    }
    state = state.copyWith(
      phase: LearningGenerationPhase.failed,
      failure: kind,
      busy: false,
    );
  }

  void _setCancelled() {
    _cancelToken = null;
    state = const LearningGenerationState(
      phase: LearningGenerationPhase.cancelled,
    );
  }

  static LearningGenerationPhase _phaseForStage(LearningGenerationStage stage) {
    return switch (stage) {
      // Task 6 finalizes the UI copy; the extraction stage surfaces as the
      // generating phase for now.
      LearningGenerationStage.extracting ||
      LearningGenerationStage.generating ||
      LearningGenerationStage.repairing => LearningGenerationPhase.generating,
      LearningGenerationStage.reviewing => LearningGenerationPhase.reviewing,
      LearningGenerationStage.merging => LearningGenerationPhase.merging,
      LearningGenerationStage.validating => LearningGenerationPhase.validating,
    };
  }

  static LearningGenerationFailureKind _mapLlmFailure(LlmFailureKind kind) {
    return switch (kind) {
      LlmFailureKind.configuration => LearningGenerationFailureKind.noModel,
      LlmFailureKind.unauthorized => LearningGenerationFailureKind.unauthorized,
      LlmFailureKind.modelOrEndpointNotFound =>
        LearningGenerationFailureKind.modelNotFound,
      LlmFailureKind.rateLimited => LearningGenerationFailureKind.rateLimited,
      LlmFailureKind.server => LearningGenerationFailureKind.server,
      LlmFailureKind.network => LearningGenerationFailureKind.network,
      LlmFailureKind.invalidResponse =>
        LearningGenerationFailureKind.invalidJson,
      LlmFailureKind.cancelled => LearningGenerationFailureKind.cancelled,
    };
  }

  void _editFile(LearningContentFile Function(LearningContentFile file) edit) {
    final draft = state.draft;
    if (draft == null || state.busy) {
      return;
    }
    state = state.copyWith(
      draft: draft.copyWith(file: edit(draft.file)),
      clearDraftFailure: true,
    );
    validateDraft();
  }

  void _handleReReviewFailure(
    LearningGenerationFailureKind kind,
    CancelToken token,
    int runId,
  ) {
    if (runId != _runId) {
      return;
    }
    _cancelToken = null;
    final cancelled =
        kind == LearningGenerationFailureKind.cancelled || token.isCancelled;
    state = state.copyWith(
      phase: state.draft == null && cancelled
          ? LearningGenerationPhase.cancelled
          : LearningGenerationPhase.ready,
      failure: cancelled ? null : kind,
      draftFailure: cancelled ? null : kind,
      busy: false,
    );
  }

  /// Lossless [LearningWord] view for `generator.reviewWord`.
  static ChunkWordDraft _toChunkWordDraft(LearningWord word) {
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

  /// Converts a reviewed chunk draft back to [LearningWord].
  ///
  /// The word keeps its existing ID; questions reuse the ID of the reviewed
  /// question with the same type and stem, and genuinely new questions get a
  /// fresh UUID.
  LearningWord _fromChunkWordDraft(LearningWord word, ChunkWordDraft reviewed) {
    final idsBySignature = <String, List<String>>{};
    for (final question in word.questions) {
      idsBySignature
          .putIfAbsent(_questionSignature(question), () => [])
          .add(question.id);
    }
    final questions = <LearningQuestion>[
      for (final draft in reviewed.questions)
        LearningQuestion(
          id:
              _takeQuestionId(idsBySignature, _draftQuestionSignature(draft)) ??
              uuid.v4(),
          wordId: word.id,
          type: draft.type,
          stem: draft.stem,
          answers: draft.answers,
          options: draft.options,
          explanation: draft.explanation,
          caseSensitive: draft.caseSensitive,
          formKey: draft.formKey,
        ),
    ];
    return LearningWord(
      id: word.id,
      headword: reviewed.headword,
      reading: reviewed.reading,
      partOfSpeech: reviewed.partOfSpeech,
      definitions: reviewed.definitions,
      examples: reviewed.examples,
      senseKey: reviewed.senseKey,
      forms: reviewed.forms,
      questions: questions,
    );
  }

  static String _questionSignature(LearningQuestion question) {
    return '${question.type.jsonValue}|${question.stem}';
  }

  static String _draftQuestionSignature(ChunkQuestionDraft question) {
    return '${question.type.jsonValue}|${question.stem}';
  }

  static String? _takeQuestionId(
    Map<String, List<String>> idsBySignature,
    String signature,
  ) {
    final ids = idsBySignature[signature];
    if (ids == null || ids.isEmpty) {
      return null;
    }
    return ids.removeAt(0);
  }

  static LearningQuestion _withQuestionId(
    LearningQuestion question,
    String id,
  ) {
    return LearningQuestion(
      id: id,
      wordId: question.wordId,
      type: question.type,
      stem: question.stem,
      answers: question.answers,
      options: question.options,
      explanation: question.explanation,
      caseSensitive: question.caseSensitive,
      formKey: question.formKey,
    );
  }

  static void _requireIndex(int index, int length, String name) {
    if (index < 0 || index >= length) {
      throw RangeError.index(index, null, name, null, length);
    }
  }
}
