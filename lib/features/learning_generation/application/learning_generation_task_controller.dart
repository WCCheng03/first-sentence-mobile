import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/diagnostics/app_diagnostics.dart';
import '../../../core/io/device_file_gateway.dart';
import '../../local_ai/domain/llm_provider_models.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../../local_learning/data/learning_library_repository.dart';
import '../../local_learning/domain/content_codec.dart';
import '../../local_learning/domain/learning_clock.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import '../background/generated_draft_store.dart';
import '../background/learning_generation_background_service.dart';
import '../background/learning_generation_task_models.dart';
import '../background/learning_generation_task_store.dart';
import '../data/learning_material_generator.dart';
import '../domain/generated_pack_merger.dart';
import '../domain/generation_call_counts.dart';
import '../domain/generation_failure.dart';
import '../domain/generation_gap_models.dart';
import '../domain/generation_retry_policy.dart';
import '../domain/learning_generation_draft.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/reviewed_chunk_draft.dart';
import 'generation_diagnostics.dart';
import 'learning_generation_controller.dart';

/// Result of asking the controller to start a new generation task.
enum LearningGenerationStartResult { started, alreadyActive, failed }

/// Persistent state of the one background learning-generation task.
class LearningGenerationTaskState {
  const LearningGenerationTaskState({
    this.snapshot,
    this.busy = false,
    this.failure,
  });

  final LearningGenerationTaskSnapshot? snapshot;
  final bool busy;
  final GenerationFailure? failure;

  /// Backward-compatible kind access; new UI must use the typed [failure].
  LearningGenerationFailureKind? get failureKind => failure?.kind;

  bool get hasActiveTask {
    final value = snapshot;
    if (value == null) {
      return false;
    }
    return switch (value.phase) {
      LearningGenerationTaskPhase.cancelled ||
      LearningGenerationTaskPhase.failed ||
      LearningGenerationTaskPhase.expired ||
      LearningGenerationTaskPhase.imported => false,
      _ => true,
    };
  }

  LearningGenerationTaskState copyWith({
    LearningGenerationTaskSnapshot? snapshot,
    bool clearSnapshot = false,
    bool? busy,
    GenerationFailure? failure,
    bool clearFailure = false,
  }) {
    return LearningGenerationTaskState(
      snapshot: clearSnapshot ? null : (snapshot ?? this.snapshot),
      busy: busy ?? this.busy,
      failure: clearFailure ? null : (failure ?? this.failure),
    );
  }
}

/// Owns the lifecycle of the encrypted background-generation task.
class LearningGenerationTaskController
    extends StateNotifier<LearningGenerationTaskState> {
  LearningGenerationTaskController({
    required this.store,
    required this.backgroundService,
    GeneratedDraftStore? draftStore,
    Duration draftAutosaveDebounce = const Duration(milliseconds: 500),
    this.uuid = const Uuid(),
    this.clock = const SystemLearningClock(),
    this.merger,
    this.restoreDraft,
    this.diagnostics,
    StructuredOutputModeCache? outputModes,
  }) : _outputModes = outputModes ?? StructuredOutputModeCache(),
       super(const LearningGenerationTaskState()) {
    _draftStore = draftStore ?? const _NoopGeneratedDraftStore();
    _draftAutosaveDebounce = draftAutosaveDebounce;
    _resetDraftAutosave();
    _progressSubscription = backgroundService.progress.listen(
      handleProgress,
      onError: (_) => _handleInfrastructureFailure(),
    );
    _phaseSubscription = backgroundService.phases.listen(
      _handlePhase,
      onError: (_) => _handleInfrastructureFailure(),
    );
  }

  final LearningGenerationTaskStore store;
  final StructuredOutputModeCache _outputModes;

  Map<String, StructuredOutputMode> _outputModesSnapshot() {
    final result = <String, StructuredOutputMode>{};
    for (final entry in _outputModes.toJson().entries) {
      final name = entry.value;
      if (name is! String) {
        continue;
      }
      for (final mode in StructuredOutputMode.values) {
        if (mode.name == name) {
          result[entry.key] = mode;
          break;
        }
      }
    }
    return result;
  }

  late final GeneratedDraftStore _draftStore;
  late final Duration _draftAutosaveDebounce;
  late GeneratedDraftAutosave _draftAutosave;
  final LearningGenerationBackgroundService backgroundService;
  final Uuid uuid;
  final LearningClock clock;
  final LearningPackMerger? merger;

  /// Bounded, redacted generation diagnostics; null disables recording.
  final AppDiagnostics? diagnostics;
  final void Function(
    LearningGenerationDraft draft,
    Map<String, PackConflictChoice> conflictChoices, {
    bool draftRestoredFromBackup,
  })?
  restoreDraft;

  late final StreamSubscription<LearningGenerationTaskProgress>
  _progressSubscription;
  late final StreamSubscription<LearningGenerationTaskPhase> _phaseSubscription;
  Future<void> _writeChain = Future<void>.value();

  /// Latest typed task failure, exposed for callers that only hold the notifier.
  GenerationFailure? get failure => state.failure;

  /// Backward-compatible failure kind access for existing call sites.
  LearningGenerationFailureKind? get failureKind => state.failureKind;

  bool _bootstrapped = false;
  Future<void>? _bootstrapFuture;
  bool _finalizingReady = false;
  bool _cleaningTerminal = false;
  LearningContentFile? _lastValidDraftFile;

  /// Set when the encrypted work draft was unreadable and the restore fell
  /// back to the task snapshot; surfaced to the foreground UI exactly once.
  bool _corruptDraftFallback = false;

  bool _consumeCorruptDraftFallback() {
    final value = _corruptDraftFallback;
    _corruptDraftFallback = false;
    return value;
  }

  Future<void>? _importPhasePersistence;

  void _resetDraftAutosave() {
    _draftAutosave = GeneratedDraftAutosave(
      store: _draftStore,
      debounce: _draftAutosaveDebounce,
      onError: _handleDraftSaveFailure,
    );
  }

  Future<LearningGenerationStartResult> start({
    required PickedDeviceFile file,
    required LlmProfile profile,
    LearningLanguage? language,
    GenerationRetryPolicy retryPolicy = const GenerationRetryPolicy(),
  }) async {
    if (!_bootstrapped) {
      await bootstrap();
    }
    if (state.busy || state.hasActiveTask) {
      return LearningGenerationStartResult.alreadyActive;
    }

    state = state.copyWith(busy: true, clearFailure: true, clearSnapshot: true);
    await _writeChain;
    await _draftAutosave.close();

    final now = clock.nowUtc();
    final taskId = 'learning.${uuid.v4()}';
    final packId = 'generated.${uuid.v4()}';
    final snapshot = LearningGenerationTaskSnapshot(
      taskId: taskId,
      packId: packId,
      phase: LearningGenerationTaskPhase.preparing,
      createdAt: now,
      updatedAt: now,
      exportedAt: now,
      model: LearningGenerationTaskModelSnapshot.fromProfile(profile),
      language: language,
      retryPolicy: retryPolicy,
      sourceFileName: file.fileName,
      structuredOutputModes: _outputModesSnapshot(),
      progress: const LearningGenerationTaskProgress(
        completedChunks: 0,
        totalChunks: 0,
        activeChunks: 0,
        stage: LearningGenerationStage.generating,
      ),
    );

    // Persistence first: a failed store write must not leave the background
    // service running against missing task data.
    try {
      await store.delete();
      await _draftStore.delete();
      _lastValidDraftFile = null;
      _importPhasePersistence = null;
      _resetDraftAutosave();
      await store.writeSourceBytes(taskId, file.bytes);
      await store.writeSnapshot(snapshot);
    } catch (error, stackTrace) {
      await _cleanupFailedStart();
      _recordError(error, stackTrace);
      state = LearningGenerationTaskState(
        failure: _unknownFailure(stage: LearningGenerationStage.generating),
      );
      _recordGenerationEvent(
        'taskStartFailed',
        failureKind: LearningGenerationFailureKind.unknown,
      );
      return LearningGenerationStartResult.failed;
    }

    // Service start is its own failure class: a stale foreground service
    // (left behind by a cancelled or failed run) makes this step fail even
    // though the task data is intact. Users get an actionable message and
    // the raw error is recorded for diagnostics instead of vanishing into
    // an unknown failure.
    try {
      await backgroundService.start(taskId);
    } catch (error, stackTrace) {
      await _cleanupFailedStart();
      _recordError(error, stackTrace);
      state = LearningGenerationTaskState(
        failure: GenerationFailure.fromKind(
          LearningGenerationFailureKind.taskStartFailed,
          stage: LearningGenerationStage.generating,
        ),
      );
      _recordGenerationEvent(
        'taskStartFailed',
        failureKind: LearningGenerationFailureKind.taskStartFailed,
      );
      return LearningGenerationStartResult.failed;
    }

    state = LearningGenerationTaskState(snapshot: snapshot);
    _recordGenerationEvent('taskStarted');
    return LearningGenerationStartResult.started;
  }

  /// Best-effort teardown after a failed start. The caller keeps the original
  /// start failure; cleanup errors are recorded, never surfaced instead of it.
  Future<void> _cleanupFailedStart() async {
    try {
      await backgroundService.stop();
    } catch (error, stackTrace) {
      _recordError(error, stackTrace);
    }
    try {
      await _draftAutosave.close();
      await store.delete();
      await _draftStore.delete();
    } catch (error, stackTrace) {
      _recordError(error, stackTrace);
    }
    _resetDraftAutosave();
  }

  /// Records the concrete error behind a safe failure. AppDiagnostics stores
  /// only the runtime type and a bounded stack trace, never provider content.
  void _recordError(Object error, StackTrace stackTrace) {
    final diagnostics = this.diagnostics;
    if (diagnostics == null) {
      return;
    }
    try {
      diagnostics.record(error, stackTrace, source: 'learning-generation');
    } on Object {
      // Diagnostics must never destabilize the generation flow.
    }
  }

  Future<void> bootstrap() {
    if (_bootstrapped) {
      return Future<void>.value();
    }
    final inFlight = _bootstrapFuture;
    if (inFlight != null) {
      return inFlight;
    }
    late final Future<void> future;
    future = _bootstrapInternal().whenComplete(() {
      if (identical(_bootstrapFuture, future)) {
        _bootstrapFuture = null;
      }
    });
    _bootstrapFuture = future;
    return future;
  }

  Future<void> _bootstrapInternal() async {
    await _writeChain;
    state = state.copyWith(busy: true, clearFailure: true);
    var finalizeAfterBootstrap = false;
    LearningGenerationTaskSnapshot? currentSnapshot;

    try {
      final restored = await store.readSnapshot();
      currentSnapshot = restored;
      if (restored == null) {
        state = const LearningGenerationTaskState();
        _bootstrapped = true;
        return;
      }

      final now = clock.nowUtc();
      final expiredPhase =
          restored.phase == LearningGenerationTaskPhase.expired;
      final terminal =
          restored.phase == LearningGenerationTaskPhase.cancelled ||
          restored.phase == LearningGenerationTaskPhase.imported ||
          expiredPhase;
      final expired = !terminal && restored.isExpired(now);
      if (terminal || expired) {
        await _draftAutosave.close();
        await backgroundService.stop();
        await store.delete();
        try {
          await _draftStore.delete();
        } catch (_) {
          // Task cleanup remains authoritative if draft cleanup fails.
        }
        _lastValidDraftFile = null;
        _importPhasePersistence = null;
        _resetDraftAutosave();
        if (expired || expiredPhase) {
          try {
            await store.writeExpiredNotice(
              ExpiredGenerationNotice(
                taskId: restored.taskId,
                expiredAt: restored.expiresAt,
              ),
            );
          } catch (_) {
            // Expiry cleanup must still clear the task if the notice fails.
          }
        }
        _recordGenerationEvent('taskExpired', snapshot: restored);
        state = const LearningGenerationTaskState();
        _bootstrapped = true;
        return;
      }

      var snapshot = restored;
      if (snapshot.phase == LearningGenerationTaskPhase.importing) {
        snapshot = snapshot.copyWith(
          phase: LearningGenerationTaskPhase.ready,
          updatedAt: clock.nowUtc(),
        );
        await store.writeSnapshot(snapshot);
        currentSnapshot = snapshot;
      }
      if (snapshot.phase == LearningGenerationTaskPhase.preparing ||
          snapshot.phase == LearningGenerationTaskPhase.running) {
        snapshot = snapshot.markRunningChunksPending().copyWith(
          phase: LearningGenerationTaskPhase.running,
          updatedAt: clock.nowUtc(),
        );
        await store.writeSnapshot(snapshot);
        currentSnapshot = snapshot;
        await backgroundService.start(snapshot.taskId);
      } else if (snapshot.phase == LearningGenerationTaskPhase.retryScheduled) {
        final progress = snapshot.progress;
        snapshot = snapshot.copyWith(
          updatedAt: clock.nowUtc(),
          runningChunkIndices: const {},
          progress: LearningGenerationTaskProgress(
            completedChunks: progress.completedChunks,
            totalChunks: progress.totalChunks,
            activeChunks: 0,
            stage: progress.stage,
            currentChunkIndex: progress.currentChunkIndex,
            retryingChunks: progress.retryingChunks,
            nextAutoRetryAt: progress.nextAutoRetryAt,
          ),
        );
        await store.writeSnapshot(snapshot);
        currentSnapshot = snapshot;
        await backgroundService.start(snapshot.taskId);
      }
      state = LearningGenerationTaskState(snapshot: snapshot);
      _bootstrapped = true;
      finalizeAfterBootstrap =
          snapshot.phase == LearningGenerationTaskPhase.awaitingMerge ||
          snapshot.phase == LearningGenerationTaskPhase.merging ||
          snapshot.phase == LearningGenerationTaskPhase.validating ||
          snapshot.phase == LearningGenerationTaskPhase.ready;
    } catch (_) {
      final preserved = currentSnapshot;
      if (preserved == null) {
        state = LearningGenerationTaskState(
          failure: _unknownFailure(stage: LearningGenerationStage.generating),
        );
      } else {
        final preservedProgress = preserved.progress;
        final paused = preserved.copyWith(
          phase: LearningGenerationTaskPhase.paused,
          updatedAt: clock.nowUtc(),
          runningChunkIndices: const {},
          failureKind: LearningGenerationFailureKind.unknown,
          progress: LearningGenerationTaskProgress(
            completedChunks: preservedProgress.completedChunks,
            totalChunks: preservedProgress.totalChunks,
            activeChunks: 0,
            stage: preservedProgress.stage,
            currentChunkIndex: preservedProgress.currentChunkIndex,
            retryingChunks: preservedProgress.retryingChunks,
            nextAutoRetryAt: preservedProgress.nextAutoRetryAt,
          ),
        );
        try {
          await store.writeSnapshot(paused);
        } catch (_) {
          // Keep the paused snapshot in memory so a new task cannot overwrite it.
        }
        state = LearningGenerationTaskState(
          snapshot: paused,
          failure: _unknownFailure(stage: preservedProgress.stage),
        );
        _bootstrapped = true;
      }
    } finally {
      if (mounted) {
        state = state.copyWith(busy: false);
      }
    }
    if (finalizeAfterBootstrap && mounted) {
      await prepareReadyDraft();
    }
  }

  Future<void> cancel() async {
    final snapshot = state.snapshot;
    if (snapshot == null || state.busy) {
      return;
    }
    // A failed task is no longer active, but the user must still be able to
    // discard it: it stops the background service and deletes the task data.
    final discardable =
        state.hasActiveTask ||
        snapshot.phase == LearningGenerationTaskPhase.failed;
    if (!discardable) {
      return;
    }
    state = state.copyWith(busy: true, clearFailure: true);
    await _writeChain;
    await _draftAutosave.close();

    try {
      await backgroundService.cancel();
      await backgroundService.stop();
    } catch (error, stackTrace) {
      // Stopping is best-effort; the local task must still be discarded. The
      // concrete error is recorded: a silent stop failure is exactly what
      // leaves a stale service behind and breaks the next task start.
      _recordError(error, stackTrace);
    }

    final cancelled = snapshot.copyWith(
      phase: LearningGenerationTaskPhase.cancelled,
      updatedAt: clock.nowUtc(),
      runningChunkIndices: const {},
      failureKind: LearningGenerationFailureKind.cancelled,
      progress: LearningGenerationTaskProgress(
        completedChunks: snapshot.progress.completedChunks,
        totalChunks: snapshot.progress.totalChunks,
        activeChunks: 0,
        stage: snapshot.progress.stage,
      ),
    );
    try {
      await store.writeSnapshot(cancelled);
    } catch (_) {
      // Deletion below is still mandatory even if the marker cannot be saved.
    }
    try {
      await store.delete();
    } catch (_) {
      // A failed cleanup must not re-activate the cancelled task in the UI.
    }
    try {
      await _draftStore.delete();
    } catch (_) {
      // Draft cleanup is best-effort after cancellation.
    }
    _recordGenerationEvent('taskCancelled', snapshot: cancelled);
    _lastValidDraftFile = null;
    _importPhasePersistence = null;
    _resetDraftAutosave();
    state = const LearningGenerationTaskState();
  }

  /// Explicitly abandons the active task after the user chooses to discard
  /// it. Returns whether an active task was discarded; callers must not treat
  /// a false result as a silent success.
  Future<bool> discardActiveTask() async {
    final snapshot = state.snapshot;
    if (snapshot == null || state.busy || !state.hasActiveTask) {
      return false;
    }
    await cancel();
    return true;
  }

  Future<void> replaceModelProfile(LlmProfile profile) async {
    final current = state.snapshot;
    if (current == null || state.busy) {
      return;
    }
    state = state.copyWith(busy: true, clearFailure: true);
    await _writeChain;

    final scheduledRetries = [
      for (final checkpoint in current.chunkCheckpoints)
        if (checkpoint.reviewedDraft == null &&
            checkpoint.nextAutoRetryAt != null)
          checkpoint,
    ];
    final recoverScheduledRetry =
        current.phase == LearningGenerationTaskPhase.paused &&
        scheduledRetries.isNotEmpty;
    DateTime? nextRetryAt;
    final retryingChunks = <int>{};
    for (final checkpoint in scheduledRetries) {
      retryingChunks.add(checkpoint.index);
      final retryAt = checkpoint.nextAutoRetryAt!;
      if (nextRetryAt == null || retryAt.isBefore(nextRetryAt)) {
        nextRetryAt = retryAt;
      }
    }
    final replacement = current.copyWith(
      phase: recoverScheduledRetry
          ? LearningGenerationTaskPhase.retryScheduled
          : LearningGenerationTaskPhase.running,
      updatedAt: clock.nowUtc(),
      runningChunkIndices: const {},
      clearFailure: true,
      clearFailureIssues: true,
      progress: LearningGenerationTaskProgress(
        completedChunks: current.progress.completedChunks,
        totalChunks: current.progress.totalChunks,
        activeChunks: 0,
        stage: current.progress.stage,
        currentChunkIndex: recoverScheduledRetry
            ? (current.progress.currentChunkIndex ??
                  (retryingChunks.isEmpty ? null : retryingChunks.first))
            : null,
        retryingChunks: recoverScheduledRetry ? retryingChunks : const {},
        nextAutoRetryAt: recoverScheduledRetry ? nextRetryAt : null,
      ),
    );
    final withModel = replacement.copyWith(
      model: LearningGenerationTaskModelSnapshot.fromProfile(profile),
    );

    try {
      await backgroundService.stop();
      await store.writeSnapshot(withModel);
      await backgroundService.start(withModel.taskId);
      state = LearningGenerationTaskState(snapshot: withModel);
      _recordGenerationEvent('taskResumed', snapshot: withModel);
    } catch (_) {
      final paused = withModel.copyWith(
        phase: LearningGenerationTaskPhase.paused,
        updatedAt: clock.nowUtc(),
        failureKind: LearningGenerationFailureKind.noModel,
      );
      try {
        await store.writeSnapshot(paused);
      } catch (_) {
        // Keep the in-memory paused state even if persistence is unavailable.
      }
      state = LearningGenerationTaskState(
        snapshot: paused,
        failure: GenerationFailure.fromKind(
          LearningGenerationFailureKind.noModel,
          stage: current.progress.stage,
        ),
      );
      _recordGenerationEvent(
        'taskResumeFailed',
        snapshot: paused,
        failureKind: LearningGenerationFailureKind.noModel,
      );
    }
  }

  /// Resumes a paused task with its stored model, without going through the
  /// model settings screen. Completed chunks are kept; only pending or failed
  /// chunks are generated again.
  Future<void> resume() async {
    final current = state.snapshot;
    if (current == null || state.busy) {
      return;
    }
    if (current.phase != LearningGenerationTaskPhase.paused) {
      return;
    }
    await replaceModelProfile(current.model.toProfile());
  }

  /// Explicitly regenerates only the words and chunks that were skipped.
  ///
  /// The reset snapshot is persisted before restarting the same background
  /// task so a cold start never resumes the old gap markers. Completed words
  /// and the current ready draft stay untouched until a new ready snapshot
  /// arrives. A failed service start restores the prior skipped state.
  Future<bool> retrySkippedWords() async {
    final current = state.snapshot;
    if (!mounted ||
        current == null ||
        state.busy ||
        !state.hasActiveTask ||
        (current.phase != LearningGenerationTaskPhase.ready &&
            current.phase != LearningGenerationTaskPhase.paused)) {
      return false;
    }
    final hasSkippedUnits =
        current.skippedWords.isNotEmpty ||
        current.skippedChunks.isNotEmpty ||
        current.chunkCheckpoints.any(
          (checkpoint) => checkpoint.wordStates.any(
            (word) => word.status == GenerationWordStatus.skipped,
          ),
        );
    if (!hasSkippedUnits) {
      return false;
    }

    final taskId = current.taskId;
    state = state.copyWith(busy: true, clearFailure: true);
    await _writeChain;
    if (!mounted || state.snapshot?.taskId != taskId) {
      if (mounted) {
        state = state.copyWith(busy: false);
      }
      return false;
    }

    final restarted = current.resetSkippedUnits(clock.nowUtc());
    try {
      await store.writeSnapshot(restarted);
    } catch (error, stackTrace) {
      _recordError(error, stackTrace);
      if (mounted) {
        state = state.copyWith(
          snapshot: current,
          busy: false,
          failure: _unknownFailure(stage: current.progress.stage),
        );
      }
      return false;
    }

    try {
      await backgroundService.start(restarted.taskId);
    } catch (error, stackTrace) {
      _recordError(error, stackTrace);
      // A partially started Android service can keep running against the
      // rolled-back task unless it is explicitly stopped. Stop failures are
      // recorded by the helper and must not replace the start failure.
      await _stopBackgroundBestEffort();
      try {
        await store.writeSnapshot(current);
      } catch (restoreError, restoreStackTrace) {
        _recordError(restoreError, restoreStackTrace);
      }
      if (mounted) {
        state = state.copyWith(
          snapshot: current,
          busy: false,
          failure: GenerationFailure.fromKind(
            LearningGenerationFailureKind.taskStartFailed,
            stage: current.progress.stage,
          ),
        );
      }
      _recordGenerationEvent(
        'skippedWordsRetryFailed',
        snapshot: current,
        failureKind: LearningGenerationFailureKind.taskStartFailed,
      );
      return false;
    }

    if (mounted) {
      state = LearningGenerationTaskState(snapshot: restarted);
    }
    _recordGenerationEvent('skippedWordsRetryStarted', snapshot: restarted);
    return true;
  }

  /// Stops the pending automatic-retry wait without deleting the task.
  ///
  /// The background run pauses itself and persists the disabled auto-retry
  /// policy. The controller then normalizes the paused snapshot so no stale
  /// retry deadline, retrying-chunk marker or enabled policy can survive the
  /// optimistic transition.
  Future<void> stopAutoRetry() async {
    final current = state.snapshot;
    if (!mounted || current == null || state.busy || !state.hasActiveTask) {
      return;
    }
    if (current.phase != LearningGenerationTaskPhase.retryScheduled &&
        current.phase != LearningGenerationTaskPhase.running) {
      return;
    }
    final wasWaiting =
        current.phase == LearningGenerationTaskPhase.retryScheduled;
    _recordGenerationEvent('retryStopped', snapshot: current);

    // The run persists the authoritative paused snapshot (with the disabled
    // policy) before it emits the paused phase; wait for it briefly so the
    // normalization below starts from authoritative data.
    StreamSubscription<LearningGenerationTaskPhase>? pausedSubscription;
    Future<void> settled = Future<void>.value();
    Timer? settleTimer;
    if (wasWaiting) {
      final pausedCompleter = Completer<void>();
      pausedSubscription = backgroundService.phases
          .where((phase) => phase == LearningGenerationTaskPhase.paused)
          .listen((_) {
            if (!pausedCompleter.isCompleted) {
              pausedCompleter.complete();
            }
          });
      // A cancellable fallback so no timer outlives the stop request (tests
      // fail on pending timers, and a leaked wait would delay the restart).
      settleTimer = Timer(const Duration(seconds: 5), () {
        if (!pausedCompleter.isCompleted) {
          pausedCompleter.complete();
        }
      });
      settled = pausedCompleter.future;
    }
    try {
      await backgroundService.stopAutoRetry();
    } catch (_) {
      // The control signal is best-effort; the normalization below still
      // keeps the UI consistent and the snapshot authoritative.
    }
    if (wasWaiting) {
      await settled;
      settleTimer?.cancel();
      await pausedSubscription!.cancel();
    }
    if (!mounted) {
      return;
    }
    await _normalizeStoppedRetryState();
  }

  /// Immediately retries without waiting for the pending auto-retry deadline.
  ///
  /// The retry consumes the failed segment's single auto-retry budget (which
  /// was already recorded when the wait was scheduled) but never changes the
  /// task-level auto-retry policy: only an explicit stop disables it. A
  /// pending wait is cleared from the snapshot before the restart, so the
  /// wait cannot be re-armed.
  Future<void> retryNow() async {
    final current = state.snapshot;
    if (!mounted || current == null || state.busy || !state.hasActiveTask) {
      return;
    }
    if (current.phase == LearningGenerationTaskPhase.retryScheduled) {
      await _normalizeImmediateRetryState();
    }
    if (!mounted || state.busy) {
      return;
    }

    // Re-read the authoritative snapshot; never restart from the in-memory
    // view alone, because it can still carry a stale retry deadline.
    var latest = state.snapshot;
    try {
      final persisted = await store.readSnapshot();
      if (mounted && persisted != null && persisted.taskId == latest?.taskId) {
        latest = persisted;
      }
    } catch (_) {
      // The in-memory snapshot remains the fallback.
    }
    if (!mounted || latest == null || state.busy) {
      return;
    }
    if (latest.phase != LearningGenerationTaskPhase.paused) {
      return;
    }
    if (_hasPendingRetryState(latest)) {
      // Force-normalize so the restart cannot resurrect the wait. The policy
      // stays untouched: only an explicit stop disables task auto retry.
      latest = _normalizedImmediateSnapshot(latest);
      try {
        await _queueStoreWrite(latest);
      } catch (_) {
        // The in-memory normalized snapshot still prevents a re-armed wait.
      }
      if (!mounted) {
        return;
      }
      state = state.copyWith(snapshot: latest);
    }
    _recordGenerationEvent('manualRetryRequested', snapshot: latest);
    await replaceModelProfile(latest.model.toProfile());
  }

  bool _hasPendingRetryState(LearningGenerationTaskSnapshot snapshot) {
    return snapshot.phase == LearningGenerationTaskPhase.retryScheduled ||
        snapshot.progress.nextAutoRetryAt != null ||
        snapshot.progress.retryingChunks.isNotEmpty ||
        snapshot.chunkCheckpoints.any(
          (checkpoint) => checkpoint.nextAutoRetryAt != null,
        );
  }

  /// Like [_normalizedStoppedSnapshot], but the task-level auto-retry policy
  /// is preserved: an immediate retry consumes the per-chunk budget without
  /// disabling automatic retries for the rest of the task.
  LearningGenerationTaskSnapshot _normalizedImmediateSnapshot(
    LearningGenerationTaskSnapshot snapshot,
  ) {
    return snapshot.copyWith(
      phase: LearningGenerationTaskPhase.paused,
      runningChunkIndices: const {},
      failedChunkIndices: {
        ...snapshot.failedChunkIndices,
        ...snapshot.progress.retryingChunks,
      },
      updatedAt: clock.nowUtc(),
      progress: LearningGenerationTaskProgress(
        completedChunks: snapshot.progress.completedChunks,
        totalChunks: snapshot.progress.totalChunks,
        activeChunks: 0,
        stage: snapshot.progress.stage,
        currentChunkIndex: snapshot.progress.currentChunkIndex,
        retryingChunks: const {},
        nextAutoRetryAt: null,
      ),
      chunkCheckpoints: [
        for (final checkpoint in snapshot.chunkCheckpoints)
          checkpoint.copyWith(clearNextAutoRetryAt: true),
      ],
    );
  }

  /// Pauses the snapshot with every retry-wait trace cleared, so a restart
  /// from it runs immediately and cannot resurrect the disabled policy.
  LearningGenerationTaskSnapshot _normalizedStoppedSnapshot(
    LearningGenerationTaskSnapshot snapshot,
  ) {
    final hadPendingWait = _hasPendingRetryState(snapshot);
    return snapshot.copyWith(
      phase: LearningGenerationTaskPhase.paused,
      runningChunkIndices: const {},
      failedChunkIndices: {
        ...snapshot.failedChunkIndices,
        ...snapshot.progress.retryingChunks,
      },
      retryPolicy: hadPendingWait
          ? snapshot.retryPolicy.copyWith(networkAutoRetryEnabled: false)
          : null,
      updatedAt: clock.nowUtc(),
      progress: LearningGenerationTaskProgress(
        completedChunks: snapshot.progress.completedChunks,
        totalChunks: snapshot.progress.totalChunks,
        activeChunks: 0,
        stage: snapshot.progress.stage,
        currentChunkIndex: snapshot.progress.currentChunkIndex,
        retryingChunks: const {},
        nextAutoRetryAt: null,
      ),
      chunkCheckpoints: [
        for (final checkpoint in snapshot.chunkCheckpoints)
          checkpoint.copyWith(clearNextAutoRetryAt: true),
      ],
    );
  }

  /// Applies [_normalizedImmediateSnapshot] to the current state when it still
  /// carries retry-wait state, and persists the normalized snapshot.
  Future<void> _normalizeImmediateRetryState() async {
    final latest = state.snapshot;
    if (latest == null || !_hasPendingRetryState(latest)) {
      return;
    }
    final normalized = _normalizedImmediateSnapshot(latest);
    state = state.copyWith(snapshot: normalized);
    try {
      await _queueStoreWrite(normalized);
    } catch (_) {
      // The normalized in-memory state still prevents a re-armed wait.
    }
    if (mounted &&
        state.snapshot?.taskId == normalized.taskId &&
        state.snapshot?.phase != LearningGenerationTaskPhase.paused) {
      state = state.copyWith(snapshot: normalized);
    }
  }

  /// Applies [_normalizedStoppedSnapshot] to the current state when it still
  /// carries retry-wait state, and persists the normalized snapshot.
  Future<void> _normalizeStoppedRetryState() async {
    final latest = state.snapshot;
    if (latest == null || !_hasPendingRetryState(latest)) {
      return;
    }
    final normalized = _normalizedStoppedSnapshot(latest);
    state = state.copyWith(snapshot: normalized);
    try {
      await _queueStoreWrite(normalized);
    } catch (_) {
      // The normalized in-memory state still prevents a re-armed wait.
    }
    // A racing store refresh may have restored the pre-normalization snapshot;
    // the authoritative write above wins, so mirror it back into memory.
    if (mounted &&
        state.snapshot?.taskId == normalized.taskId &&
        state.snapshot?.phase != LearningGenerationTaskPhase.paused) {
      state = state.copyWith(snapshot: normalized);
    }
  }

  /// Persists the user's auto-retry preference onto the active task snapshot.
  Future<void> setNetworkAutoRetryEnabled(bool enabled) async {
    final current = state.snapshot;
    if (!mounted || current == null || state.busy || !state.hasActiveTask) {
      return;
    }
    if (current.retryPolicy.networkAutoRetryEnabled == enabled) {
      return;
    }
    final updated = current.copyWith(
      retryPolicy: current.retryPolicy.copyWith(
        networkAutoRetryEnabled: enabled,
      ),
      updatedAt: clock.nowUtc(),
    );
    try {
      await _queueStoreWrite(updated);
    } catch (_) {
      // Persistence failure keeps the in-memory policy authoritative.
    }
    if (mounted && state.snapshot?.taskId == updated.taskId) {
      state = state.copyWith(snapshot: updated);
    }
  }

  /// Merges completed background chunks and restores the foreground draft.
  Future<void> prepareReadyDraft() async {
    if (!mounted || state.busy) {
      return;
    }
    final current = state.snapshot;
    if (current == null) {
      return;
    }
    if (current.phase == LearningGenerationTaskPhase.ready) {
      await _restoreReadySnapshot(current);
      return;
    }
    if (current.phase != LearningGenerationTaskPhase.awaitingMerge &&
        current.phase != LearningGenerationTaskPhase.merging &&
        current.phase != LearningGenerationTaskPhase.validating) {
      return;
    }

    final packMerger = merger;
    final draftRestorer = restoreDraft;
    final source = current.source;
    if (packMerger == null || draftRestorer == null || source == null) {
      await _failFinalization(current, LearningGenerationFailureKind.unknown);
      return;
    }
    if (current.chunks.isEmpty ||
        current.completedChunks.length != current.chunks.length) {
      await _failFinalization(
        current,
        LearningGenerationFailureKind.schemaInvalid,
      );
      return;
    }

    final merging = current.copyWith(
      phase: LearningGenerationTaskPhase.merging,
      updatedAt: clock.nowUtc(),
      runningChunkIndices: const {},
      clearFailure: true,
      clearFailureIssues: true,
      progress: LearningGenerationTaskProgress(
        completedChunks: current.completedChunks.length,
        totalChunks: current.chunks.length,
        activeChunks: 0,
        stage: LearningGenerationStage.merging,
      ),
    );
    state = LearningGenerationTaskState(snapshot: merging, busy: true);

    try {
      await _queueStoreWrite(merging);
      final completed = [...current.completedChunks]
        ..sort((left, right) => left.index.compareTo(right.index));
      final reviewed = completed
          .map((chunk) => chunk.draft)
          .toList(growable: false);
      final result = await packMerger.merge(
        source: source,
        chunks: reviewed,
        packId: current.packId,
        exportedAt: current.exportedAt,
        language: current.language,
      );
      final validating = merging.copyWith(
        phase: LearningGenerationTaskPhase.validating,
        updatedAt: clock.nowUtc(),
        progress: LearningGenerationTaskProgress(
          completedChunks: current.completedChunks.length,
          totalChunks: current.chunks.length,
          activeChunks: 0,
          stage: LearningGenerationStage.validating,
        ),
      );
      await _queueStoreWrite(validating);
      final encoded = encodeLearningContent(result.file);
      final ready = validating.copyWith(
        phase: LearningGenerationTaskPhase.ready,
        updatedAt: clock.nowUtc(),
        readyFileJson: encoded,
        draftFileId: activeGeneratedDraftFileId,
        notices: result.notices,
        wordChunkIndex: result.wordChunkIndex,
        reviewChangedCount: countReviewChangedWords(reviewed),
        clearFailure: true,
        clearFailureIssues: true,
        progress: LearningGenerationTaskProgress(
          completedChunks: current.completedChunks.length,
          totalChunks: current.chunks.length,
          activeChunks: 0,
          stage: LearningGenerationStage.validating,
        ),
      );
      final readyDraft = StoredGeneratedDraft(
        taskId: ready.taskId,
        latestFile: result.file,
        lastValidFile: result.file,
        validationIssues: const [],
        updatedAt: ready.updatedAt,
        expiresAt: ready.expiresAt,
      );
      await _draftStore.write(readyDraft);
      _lastValidDraftFile = result.file;
      await _queueStoreWrite(ready);
      if (!mounted) {
        return;
      }
      state = LearningGenerationTaskState(snapshot: ready);
      _recordGenerationEvent('taskDraftReady', snapshot: ready);
      draftRestorer(
        _draftFromSnapshot(ready, result.file),
        ready.conflictChoices,
        draftRestoredFromBackup: _consumeCorruptDraftFallback(),
      );
      await _stopBackgroundBestEffort();
    } on LearningFormatException catch (error) {
      await _failFinalization(
        current,
        LearningGenerationFailureKind.schemaInvalid,
        issues: error.errors,
      );
    } on LearningGenerationException catch (error) {
      await _failFinalization(current, error.kind, issues: error.issues);
    } catch (_) {
      await _failFinalization(current, LearningGenerationFailureKind.unknown);
    }
  }

  /// Persists edits to the separate encrypted work draft.
  ///
  /// Content edits are debounced and never rewrite the task snapshot. The
  /// snapshot is written only when the flow advances into importing, after the
  /// pending draft has been flushed and the latest checkpoint/call-count
  /// snapshot has been reloaded.
  Future<void> persistEditedState(
    LearningGenerationState generationState,
  ) async {
    final generationPhase = generationState.phase;
    if (generationPhase != LearningGenerationPhase.ready &&
        generationPhase != LearningGenerationPhase.awaitingImportConflicts &&
        generationPhase != LearningGenerationPhase.importing) {
      return;
    }
    final current = state.snapshot;
    final draft = generationState.draft;
    if (!mounted || current == null || draft == null) {
      return;
    }

    try {
      if (generationState.validationIssues.isEmpty) {
        _lastValidDraftFile = draft.file;
      }
      final lastValidFile =
          _lastValidDraftFile ?? _lastValidFileFromSnapshot(current);
      if (lastValidFile == null) {
        throw const LearningFormatException([
          LearningValidationError(
            path: r'$',
            message: 'No valid draft version is available.',
          ),
        ]);
      }
      _lastValidDraftFile = lastValidFile;

      final stored = StoredGeneratedDraft(
        taskId: current.taskId,
        latestFile: draft.file,
        lastValidFile: lastValidFile,
        validationIssues: generationState.validationIssues,
        updatedAt: clock.nowUtc(),
        expiresAt: current.expiresAt,
      );
      _draftAutosave.schedule(stored);

      if (generationPhase == LearningGenerationPhase.importing) {
        final previous = _importPhasePersistence;
        final operation = (previous ?? Future<void>.value()).then(
          (_) => _flushAndPersistImportingPhase(generationState, current),
          onError: (Object _, StackTrace __) =>
              _flushAndPersistImportingPhase(generationState, current),
        );
        _importPhasePersistence = operation;
        await operation;
      }
    } on LearningFormatException {
      if (mounted) {
        state = state.copyWith(
          failure: _failureForKind(LearningGenerationFailureKind.schemaInvalid),
        );
      }
      rethrow;
    } catch (_) {
      if (mounted) {
        state = state.copyWith(
          failure: _failureForKind(LearningGenerationFailureKind.unknown),
        );
      }
      rethrow;
    }
  }

  /// Whether an importing snapshot transition is still part of this task.
  bool get hasPendingImportPersistence => _importPhasePersistence != null;

  /// Cancels the debounce and settles all draft reads/writes without throwing
  /// a stale save failure.
  Future<void> barrierDraft() => _draftAutosave.barrier();

  Future<void> closeDraftAutosave() => _draftAutosave.close();

  /// Persists the import-phase snapshot and latest draft before content is
  /// committed. Returns false without mutating the library preflight is unsafe.
  Future<bool> prepareImportPersistence() async {
    try {
      await _awaitImportPhasePersistence();
      await flushDraft();
      return true;
    } catch (error, stackTrace) {
      _handleDraftSaveFailure(error, stackTrace);
      return false;
    }
  }

  /// Flushes any pending debounced draft write and surfaces failures.
  Future<void> flushDraft() async {
    try {
      await _draftAutosave.flush();
    } catch (error, stackTrace) {
      _handleDraftSaveFailure(error, stackTrace);
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> _flushAndPersistImportingPhase(
    LearningGenerationState generationState,
    LearningGenerationTaskSnapshot current,
  ) async {
    await flushDraft();
    await _persistImportingPhase(generationState, current);
  }

  Future<void> _persistImportingPhase(
    LearningGenerationState generationState,
    LearningGenerationTaskSnapshot current,
  ) async {
    if (!_isActiveTask(current.taskId)) {
      return;
    }
    await _writeChain;
    if (!_isActiveTask(current.taskId)) {
      return;
    }
    final latest = await store.readSnapshot();
    if (!_isActiveTask(current.taskId)) {
      return;
    }
    final base = latest != null && latest.taskId == current.taskId
        ? latest
        : current;
    final updated = base.copyWith(
      phase: LearningGenerationTaskPhase.importing,
      updatedAt: clock.nowUtc(),
      draftFileId: activeGeneratedDraftFileId,
      conflictChoices: generationState.conflictChoices,
      clearFailure: true,
      clearFailureIssues: true,
    );
    await _queueStoreWriteIfActive(updated, current.taskId);
    if (_isActiveTask(current.taskId)) {
      state = state.copyWith(snapshot: updated, clearFailure: true);
    }
  }

  Future<void> _awaitImportPhasePersistence() async {
    while (true) {
      final pending = _importPhasePersistence;
      if (pending == null) {
        return;
      }
      await pending;
      if (identical(pending, _importPhasePersistence)) {
        return;
      }
    }
  }

  bool _isActiveTask(String taskId) {
    if (!mounted) {
      return false;
    }
    final snapshot = state.snapshot;
    return snapshot?.taskId == taskId && state.hasActiveTask;
  }

  LearningContentFile? _lastValidFileFromSnapshot(
    LearningGenerationTaskSnapshot snapshot,
  ) {
    final encoded = snapshot.readyFileJson;
    if (encoded == null) {
      return null;
    }
    try {
      return decodeLearningContent(encoded);
    } on LearningFormatException {
      return null;
    }
  }

  void _handleDraftSaveFailure(Object error, StackTrace stackTrace) {
    if (!mounted) {
      return;
    }
    state = state.copyWith(
      failure: _failureForKind(
        error is LearningFormatException
            ? LearningGenerationFailureKind.schemaInvalid
            : LearningGenerationFailureKind.unknown,
      ),
    );
  }

  /// Marks a successful foreground import while the success screen is shown.
  ///
  /// The imported marker makes the next bootstrap clean the task up safely,
  /// but the draft and task files stay available until the user leaves the
  /// success screen and [completeImportedTask] runs.
  Future<void> markImportedTask() async {
    final current = state.snapshot;
    if (!mounted || current == null) {
      return;
    }
    if (current.phase == LearningGenerationTaskPhase.imported) {
      return;
    }
    try {
      await flushDraft();
    } catch (_) {
      // A failed flush is reported through the safe failure state; the
      // marker below still prevents a duplicate import after a restart.
    }
    final imported = current.copyWith(
      phase: LearningGenerationTaskPhase.imported,
      updatedAt: clock.nowUtc(),
      runningChunkIndices: const {},
      clearFailure: true,
      clearFailureIssues: true,
    );
    try {
      await _queueStoreWrite(imported);
    } catch (_) {
      // The in-memory marker still prevents a duplicate import.
    }
    if (mounted && state.snapshot?.taskId == imported.taskId) {
      state = state.copyWith(snapshot: imported);
    }
  }

  /// Finalizes a successful foreground import without racing task cleanup.
  ///
  /// Returns false and preserves the task when the import-phase snapshot or
  /// final draft save cannot complete. Deletion is attempted only after both
  /// operations settle.
  Future<bool> completeImportedTask() async {
    final current = state.snapshot;
    if (!mounted || current == null) {
      return false;
    }
    final taskId = current.taskId;
    state = state.copyWith(busy: true);

    try {
      await _awaitImportPhasePersistence();
      if (!mounted || state.snapshot?.taskId != taskId) {
        return false;
      }
      await flushDraft();
      if (!mounted || state.snapshot?.taskId != taskId) {
        return false;
      }
      await _draftAutosave.close();
      await _stopBackgroundBestEffort();

      // The editing flow persists call counts (including manual word review)
      // through the store, so the persisted snapshot must be captured before
      // the task files are deleted.
      var importedSnapshot = current;
      try {
        final persisted = await store.readSnapshot();
        if (persisted != null && persisted.taskId == taskId) {
          importedSnapshot = persisted;
        }
      } catch (_) {
        // The in-memory snapshot stays the fallback.
      }

      try {
        await store.delete();
      } catch (_) {
        // The generation flow already succeeded; cleanup retries on next launch.
      }
      try {
        await _draftStore.delete();
      } catch (_) {
        // Draft cleanup is best-effort after a successful import.
      }
      _lastValidDraftFile = null;
      _importPhasePersistence = null;
      _resetDraftAutosave();
      _recordGenerationEvent('taskImported', snapshot: importedSnapshot);
      if (mounted) {
        state = const LearningGenerationTaskState();
      }
      return true;
    } catch (error, stackTrace) {
      _handleDraftSaveFailure(error, stackTrace);
      if (mounted && state.snapshot?.taskId == taskId) {
        state = state.copyWith(busy: false);
      }
      return false;
    }
  }

  void _handlePhase(LearningGenerationTaskPhase phase) {
    if (!mounted) {
      return;
    }
    final current = state.snapshot;
    if (current == null) {
      return;
    }
    _recordPhaseEvent(phase, current);
    if (phase == LearningGenerationTaskPhase.awaitingMerge ||
        phase == LearningGenerationTaskPhase.merging ||
        phase == LearningGenerationTaskPhase.validating ||
        phase == LearningGenerationTaskPhase.ready) {
      _finalizingReady = true;
      unawaited(_refreshAndFinalize());
      return;
    }
    if (phase == LearningGenerationTaskPhase.cancelled ||
        phase == LearningGenerationTaskPhase.imported) {
      if (!state.busy) {
        unawaited(_cleanupTerminalTask());
      }
      return;
    }
    if (phase == LearningGenerationTaskPhase.paused ||
        phase == LearningGenerationTaskPhase.failed ||
        phase == LearningGenerationTaskPhase.retryScheduled) {
      state = state.copyWith(
        snapshot: current.copyWith(
          phase: phase,
          runningChunkIndices: const {},
          updatedAt: clock.nowUtc(),
        ),
      );
      unawaited(_refreshSnapshotFromStore());
    }
  }

  void _recordPhaseEvent(
    LearningGenerationTaskPhase phase,
    LearningGenerationTaskSnapshot snapshot,
  ) {
    if (phase == LearningGenerationTaskPhase.retryScheduled) {
      final progress = snapshot.progress;
      final index = progress.currentChunkIndex;
      var attempt = 0;
      if (index != null) {
        for (final checkpoint in snapshot.chunkCheckpoints) {
          if (checkpoint.index == index) {
            // Word-level retries count on the word checkpoint and extraction
            // retries on the segment budget; the chunk counter is legacy only.
            attempt = checkpoint.pendingNetworkAutoRetriesUsed + 1;
            break;
          }
        }
      }
      final nextRetryAt = progress.nextAutoRetryAt;
      _recordGenerationEvent(
        'phaseTransition',
        snapshot: snapshot,
        attempt: attempt,
        retryState: 'scheduled',
        nextRetryInMs: nextRetryAt?.difference(clock.nowUtc()).inMilliseconds,
      );
      return;
    }
    _recordGenerationEvent('phaseTransition', snapshot: snapshot);
  }

  void _recordGenerationEvent(
    String eventType, {
    LearningGenerationTaskSnapshot? snapshot,
    LearningGenerationFailureKind? failureKind,
    int? attempt,
    String? retryState,
    int? nextRetryInMs,
  }) {
    final diagnostics = this.diagnostics;
    if (diagnostics == null) {
      return;
    }
    final current = snapshot ?? state.snapshot;
    if (current == null) {
      return;
    }
    final outputMode = _dominantStructuredOutputMode(current);
    final nativeMode = _nativeStructuredOutputMode(current);
    final fallbackUsed = outputMode != null && outputMode != nativeMode;
    try {
      diagnostics.recordStructuredEvent(
        source: 'learning-generation',
        eventType: eventType,
        context: GenerationDiagnosticContext(
          phase: current.phase.name,
          chunkIndex: current.progress.currentChunkIndex,
          attempt: attempt,
          failureKind:
              failureKind?.name ??
              current.typedFailure?.kind.name ??
              current.failureKind?.name,
          retryState: retryState,
          retryDelayMs: current.retryPolicy.retryDelay.inMilliseconds,
          nextRetryInMs: nextRetryInMs,
          retryingChunkCount: current.progress.retryingChunks.length,
          callCounts: current.callCounts,
          validationIssues: current.validationIssueCounts,
          elapsedMs: clock
              .nowUtc()
              .difference(current.createdAt)
              .inMilliseconds,
          structuredOutputMode: outputMode,
          structuredOutputFallbackFrom: fallbackUsed ? nativeMode : null,
          structuredOutputFallbackTo: fallbackUsed ? outputMode : null,
          outputTruncated: _freshRetryObserved(current.callCounts),
          wordCompletedCount: current.progress.completedWords,
          wordSkippedCount: current.skippedWords.length,
          skipReasonTop: _topSkipReason(current.skippedWords),
          reviewUnavailableCount: _reviewUnavailableCount(current),
          repairRecoveredCount: _boundedRecoveryCount(
            _repairCallCount(current.callCounts),
            current.progress.completedWords,
          ),
          freshRetryRecoveredCount: _boundedRecoveryCount(
            _freshRetryCallCount(current.callCounts),
            current.progress.completedWords,
          ),
        ).toMap(),
      );
    } on Object {
      // Diagnostics must never destabilize the generation flow.
    }
  }

  static const List<String> _structuredOutputSchemaPriority = [
    'learning_word_core',
    'learning_word_questions',
    'learning_word_review',
    'learning_word_extraction',
  ];

  /// One scalar mode per event: the task cache's highest-priority successful
  /// schema. The map itself is never exported.
  String? _dominantStructuredOutputMode(LearningGenerationTaskSnapshot task) {
    for (final schema in _structuredOutputSchemaPriority) {
      final mode = task.structuredOutputModes[schema];
      if (mode != null) {
        return mode.name;
      }
    }
    final names = task.structuredOutputModes.keys.toList(growable: false)
      ..sort();
    if (names.isEmpty) {
      return null;
    }
    return task.structuredOutputModes[names.first]?.name;
  }

  String? _nativeStructuredOutputMode(LearningGenerationTaskSnapshot task) {
    return switch (task.model.protocol) {
      LlmProtocol.anthropicMessages => StructuredOutputMode.toolCall.name,
      LlmProtocol.openAiChatCompletions => StructuredOutputMode.jsonSchema.name,
    };
  }

  static bool _freshRetryObserved(GenerationCallCounts counts) {
    return counts.countFor(GenerationCallCategory.wordCoreFreshRetry) > 0 ||
        counts.countFor(GenerationCallCategory.wordQuestionsFreshRetry) > 0;
  }

  static String? _topSkipReason(List<SkippedGeneratedWord> skippedWords) {
    if (skippedWords.isEmpty) {
      return null;
    }
    final counts = <WordSkipReason, int>{};
    for (final skipped in skippedWords) {
      counts[skipped.reason] = (counts[skipped.reason] ?? 0) + 1;
    }
    final ranked = counts.entries.toList(growable: false)
      ..sort((left, right) {
        final byCount = right.value.compareTo(left.value);
        return byCount != 0
            ? byCount
            : left.key.index.compareTo(right.key.index);
      });
    return ranked.first.key.name;
  }

  static int _reviewUnavailableCount(LearningGenerationTaskSnapshot task) {
    var count = 0;
    for (final checkpoint in task.chunkCheckpoints) {
      for (final word in checkpoint.wordStates) {
        if (word.status == GenerationWordStatus.completed &&
            word.review == null) {
          count++;
        }
      }
    }
    return count;
  }

  static int _repairCallCount(GenerationCallCounts counts) {
    return counts.countFor(GenerationCallCategory.wordCoreRepair) +
        counts.countFor(GenerationCallCategory.wordQuestionsRepair) +
        counts.countFor(GenerationCallCategory.wordReviewCorrection);
  }

  static int _freshRetryCallCount(GenerationCallCounts counts) {
    return counts.countFor(GenerationCallCategory.wordCoreFreshRetry) +
        counts.countFor(GenerationCallCategory.wordQuestionsFreshRetry);
  }

  /// Without a persisted per-word recovery outcome, a call count is only an
  /// upper bound on recovered words. Clamping to completed words keeps the
  /// exported counter inside the observable task result.
  static int _boundedRecoveryCount(int calls, int completedWords) {
    if (completedWords <= 0 || calls <= 0) {
      return 0;
    }
    return calls < completedWords ? calls : completedWords;
  }

  Future<void> _cleanupTerminalTask() async {
    if (_cleaningTerminal) {
      return;
    }
    _cleaningTerminal = true;
    try {
      await _writeChain;
      await _draftAutosave.close();
      await _stopBackgroundBestEffort();
      try {
        await store.delete();
      } catch (_) {
        // A terminal in-memory state still prevents the task from resurfacing.
      }
      try {
        await _draftStore.delete();
      } catch (_) {
        // Draft cleanup is best-effort after a terminal phase.
      }
      _lastValidDraftFile = null;
      _importPhasePersistence = null;
      _resetDraftAutosave();
      if (mounted) {
        state = const LearningGenerationTaskState();
      }
    } finally {
      _cleaningTerminal = false;
    }
  }

  Future<void> _refreshAndFinalize() async {
    try {
      await _refreshSnapshotFromStore();
      await prepareReadyDraft();
    } finally {
      _finalizingReady = false;
    }
  }

  Future<void> _refreshSnapshotFromStore() async {
    if (!mounted || state.busy) {
      return;
    }
    try {
      final persisted = await store.readSnapshot();
      if (persisted == null || !mounted) {
        return;
      }
      final currentId = state.snapshot?.taskId;
      if (currentId != null && currentId != persisted.taskId) {
        return;
      }
      state = LearningGenerationTaskState(
        snapshot: persisted,
        // Restores the typed failure for persisted paused/failed snapshots,
        // including legacy snapshots that only stored the failure kind.
        failure: persisted.typedFailure,
      );
    } catch (_) {
      _handleInfrastructureFailure();
    }
  }

  Future<void> _restoreReadySnapshot(
    LearningGenerationTaskSnapshot snapshot,
  ) async {
    final draftRestorer = restoreDraft;
    final source = snapshot.source;
    if (draftRestorer == null || source == null) {
      await _failFinalization(
        snapshot,
        LearningGenerationFailureKind.schemaInvalid,
      );
      return;
    }

    try {
      final readResult = await _draftStore.read();
      final stored = readResult.draft;
      if (readResult.corruptDraftRemoved) {
        _corruptDraftFallback = true;
      }
      LearningContentFile file;
      if (stored != null && stored.taskId == snapshot.taskId) {
        file = stored.latestFile;
        _lastValidDraftFile = stored.lastValidFile;
      } else {
        if (stored != null) {
          try {
            await _draftStore.delete();
          } catch (_) {
            // Ignore stale draft cleanup and fall back to the task snapshot.
          }
        }
        final encoded = snapshot.readyFileJson;
        if (encoded == null) {
          await _failFinalization(
            snapshot,
            LearningGenerationFailureKind.schemaInvalid,
          );
          return;
        }
        file = decodeLearningContent(encoded);
        final initialDraft = StoredGeneratedDraft(
          taskId: snapshot.taskId,
          latestFile: file,
          lastValidFile: file,
          validationIssues: const [],
          updatedAt: snapshot.updatedAt,
          expiresAt: snapshot.expiresAt,
        );
        await _draftStore.write(initialDraft);
        _lastValidDraftFile = file;
      }

      if (!mounted) {
        return;
      }
      state = LearningGenerationTaskState(snapshot: snapshot);
      draftRestorer(
        _draftFromSnapshot(snapshot, file),
        snapshot.conflictChoices,
        draftRestoredFromBackup: _consumeCorruptDraftFallback(),
      );
      await _stopBackgroundBestEffort();
    } on LearningFormatException {
      await _failFinalization(
        snapshot,
        LearningGenerationFailureKind.schemaInvalid,
      );
    } catch (_) {
      await _failFinalization(snapshot, LearningGenerationFailureKind.unknown);
    }
  }

  LearningGenerationDraft _draftFromSnapshot(
    LearningGenerationTaskSnapshot snapshot,
    LearningContentFile file,
  ) {
    return draftFromSnapshot(snapshot, file);
  }

  /// Recovers a finalization failure into a resumable paused state.
  ///
  /// All completed chunks and the ready-file attempt stay in the encrypted
  /// snapshot, so a retry re-runs only merge/validate — never the paid chunk
  /// generation. `failed` stays reserved for unrecoverable task storage.
  Future<void> _failFinalization(
    LearningGenerationTaskSnapshot source,
    LearningGenerationFailureKind kind, {
    List<LearningValidationError> issues = const [],
  }) async {
    final stage = switch (source.phase) {
      LearningGenerationTaskPhase.merging => LearningGenerationStage.merging,
      LearningGenerationTaskPhase.validating ||
      LearningGenerationTaskPhase.ready => LearningGenerationStage.validating,
      _ => source.progress.stage,
    };
    final totalChunks = source.chunks.isNotEmpty
        ? source.chunks.length
        : source.progress.totalChunks;
    final paused = source.copyWith(
      phase: LearningGenerationTaskPhase.paused,
      updatedAt: clock.nowUtc(),
      runningChunkIndices: const {},
      failureKind: kind,
      failureIssues: issues,
      progress: LearningGenerationTaskProgress(
        completedChunks: source.progress.completedChunks,
        totalChunks: totalChunks,
        activeChunks: 0,
        stage: stage,
      ),
    );
    try {
      await _queueStoreWrite(paused);
    } catch (_) {
      // The in-memory failure is still actionable and retryable on next launch.
    }
    if (mounted) {
      state = LearningGenerationTaskState(
        snapshot: paused,
        failure: GenerationFailure.fromKind(
          kind,
          stage: stage,
          issues: normalizeLearningGenerationIssues(issues),
        ),
      );
    }
    _recordGenerationEvent(
      'finalizationPaused',
      snapshot: paused,
      failureKind: kind,
    );
    await _stopBackgroundBestEffort();
  }

  Future<void> _stopBackgroundBestEffort() async {
    try {
      await backgroundService.stop();
    } catch (error, stackTrace) {
      // Service cleanup is best-effort; the encrypted snapshot is authoritative.
      // The concrete error is recorded so a stale service stays diagnosable.
      _recordError(error, stackTrace);
    }
  }

  Future<void> _queueStoreWriteIfActive(
    LearningGenerationTaskSnapshot snapshot,
    String taskId,
  ) {
    final operation = _writeChain.then((_) async {
      if (!_isActiveTask(taskId)) {
        return;
      }
      await store.writeSnapshot(snapshot);
    });
    _writeChain = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  Future<void> _queueStoreWrite(LearningGenerationTaskSnapshot snapshot) {
    final operation = _writeChain.then((_) => store.writeSnapshot(snapshot));
    _writeChain = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return operation;
  }

  void handleProgress(LearningGenerationTaskProgress progress) {
    if (!mounted || _finalizingReady) {
      return;
    }
    final current = state.snapshot;
    if (current == null || !state.hasActiveTask) {
      return;
    }
    // Refresh the phase from the real persisted retry state so the retry
    // countdown/stop/immediate-retry body stays reachable.
    final waiting =
        progress.nextAutoRetryAt != null || progress.retryingChunks.isNotEmpty;
    final nextPhase = waiting
        ? LearningGenerationTaskPhase.retryScheduled
        : current.phase == LearningGenerationTaskPhase.preparing ||
              current.phase == LearningGenerationTaskPhase.retryScheduled
        ? LearningGenerationTaskPhase.running
        : current.phase;
    final updated = current.copyWith(
      phase: nextPhase,
      updatedAt: clock.nowUtc(),
      progress: progress,
    );
    // A retry wait keeps the typed failure that explains it; only a plain
    // running update clears the visible failure.
    state = state.copyWith(
      snapshot: updated,
      clearFailure: nextPhase != LearningGenerationTaskPhase.retryScheduled,
    );
  }

  GenerationFailure _failureForKind(LearningGenerationFailureKind kind) {
    return GenerationFailure.fromKind(
      kind,
      stage:
          state.snapshot?.progress.stage ?? LearningGenerationStage.generating,
    );
  }

  static GenerationFailure _unknownFailure({
    required LearningGenerationStage stage,
  }) {
    return GenerationFailure.fromKind(
      LearningGenerationFailureKind.unknown,
      stage: stage,
    );
  }

  void _handleInfrastructureFailure() {
    if (mounted) {
      state = state.copyWith(
        failure: _failureForKind(LearningGenerationFailureKind.unknown),
      );
    }
  }

  @override
  void dispose() {
    _draftAutosave.dispose();
    _progressSubscription.cancel();
    _phaseSubscription.cancel();
    super.dispose();
  }
}

class _NoopGeneratedDraftStore implements GeneratedDraftStore {
  const _NoopGeneratedDraftStore();

  @override
  Future<void> delete() async {}

  @override
  Future<GeneratedDraftReadResult> read() async {
    return const GeneratedDraftReadResult();
  }

  @override
  Future<void> write(StoredGeneratedDraft draft) async {}
}
