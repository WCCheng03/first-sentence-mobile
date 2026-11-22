import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../../local_ai/domain/structured_llm_models.dart';
import '../../local_learning/domain/learning_errors.dart';
import '../../local_learning/domain/learning_models.dart';
import '../data/learning_material_generator.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/generation_call_counts.dart';
import '../domain/generation_chunk_checkpoint.dart';
import '../domain/generation_failure.dart';
import '../domain/word_extraction_models.dart';

import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/reviewed_chunk_draft.dart';
import 'learning_generation_task_models.dart';
import 'learning_generation_task_store.dart';

/// Runs checkpointed chunk generation with the product retry policy.
///
/// Each chunk runs the two-stage word pipeline: extract the word list, then
/// generate and review every word sequentially, assembling the chunk draft
/// locally. The scheduler never retries rate limits, server faults, uncertain
/// network outcomes, configuration errors, or malformed output. Only a network
/// failure proven to happen before send is retried, once per word (segment
/// level for the extraction call), after the persisted policy delay.
///
/// A persisted repair checkpoint is resumed at most [maxResumeRepairAttempts]
/// times. After that its context is discarded and the failed stage runs fresh,
/// so a model that keeps returning malformed output can never loop on the same
/// poisoned repair request forever: every later retry becomes a genuinely new
/// attempt instead of an identical failing call.
class LearningGenerationChunkScheduler {
  const LearningGenerationChunkScheduler({
    this.maxConcurrency = 5,
    this.maxResumeRepairAttempts = 2,
  });

  final int maxConcurrency;

  /// How many times a saved repair checkpoint may be resumed before its
  /// context is dropped in favor of a fresh stage attempt.
  final int maxResumeRepairAttempts;

  Future<LearningGenerationTaskSnapshot> run({
    required LearningGenerationTaskSnapshot snapshot,
    required CheckpointedChunkGenerator generator,
    required LearningGenerationTaskStore store,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) {
    return _SchedulerRun(
      snapshot: snapshot,
      generator: generator,
      store: store,
      control: control,
      onProgress: onProgress,
      onPhase: onPhase,
      cancelToken: cancelToken,
      maxConcurrency: maxConcurrency,
      maxResumeRepairAttempts: maxResumeRepairAttempts,
    ).execute();
  }
}

class _SchedulerRun {
  _SchedulerRun({
    required this.snapshot,
    required this.generator,
    required this.store,
    required this.control,
    required this.onProgress,
    required this.cancelToken,
    required int maxConcurrency,
    required int maxResumeRepairAttempts,
    this.onPhase,
  }) : _concurrency = math.min(5, math.max(1, maxConcurrency)),
       _maxResumeRepairAttempts = math.max(0, maxResumeRepairAttempts);

  final LearningGenerationTaskSnapshot snapshot;
  final CheckpointedChunkGenerator generator;
  final LearningGenerationTaskStore store;
  final LearningGenerationTaskControl control;
  final void Function(LearningGenerationTaskProgress) onProgress;

  /// Reports the persisted user-visible phase at the same instant as
  /// [onProgress], so foreground-service and in-process adapters can forward
  /// the real retry-wait state instead of assuming the run is active.
  final void Function(LearningGenerationTaskPhase phase)? onPhase;
  final CancelToken cancelToken;
  final int _concurrency;
  final int _maxResumeRepairAttempts;

  late final Map<int, LearningMaterialChunk> _chunkByIndex;
  late final Map<int, GenerationChunkCheckpoint> _checkpoints;
  late final List<int> _pending;
  late LearningGenerationTaskSnapshot _current;
  Future<void> _writeChain = Future<void>.value();
  final Set<int> _activeIndices = <int>{};
  final Set<int> _retryingIndices = <int>{};
  DateTime? _nextAutoRetryAt;
  LearningGenerationStage _stage = LearningGenerationStage.generating;
  int? _stageChunkIndex;
  bool _schedulingBlocked = false;
  bool _cancelled = false;
  bool _paused = false;
  LearningGenerationFailureKind? _failureKind;
  _RetryCycle? _retryCycle;
  int _cursor = 0;
  LearningLanguage? _fixedLanguage;
  List<String> _generatedHeadwords = const [];

  Future<LearningGenerationTaskSnapshot> execute() async {
    if (snapshot.chunks.isEmpty) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.noExtractableText,
      );
    }
    _chunkByIndex = {for (final chunk in snapshot.chunks) chunk.index: chunk};
    _checkpoints = {
      for (final checkpoint in snapshot.chunkCheckpoints)
        checkpoint.index: checkpoint,
    };
    for (final index in _chunkByIndex.keys) {
      _checkpoints.putIfAbsent(
        index,
        () => GenerationChunkCheckpoint(index: index),
      );
    }
    _fixedLanguage = snapshot.language;
    _pending = [
      for (final index in _chunkByIndex.keys)
        if (_checkpoints[index]!.reviewedDraft == null) index,
    ]..sort();

    if (snapshot.phase == LearningGenerationTaskPhase.retryScheduled) {
      for (final index in _pending) {
        final checkpoint = _checkpoints[index]!;
        final retryAt = checkpoint.nextAutoRetryAt;
        if (checkpoint.failure != null && retryAt != null) {
          _retryingIndices.add(index);
          _nextAutoRetryAt = _earliest(_nextAutoRetryAt, retryAt);
        }
      }
      final retrying = _retryingIndices.toList(growable: false)..sort();
      if (retrying.isNotEmpty) {
        final first = _checkpoints[retrying.first]!;
        _stage = first.failure!.stage;
        _stageChunkIndex = retrying.first;
        _failureKind = first.failure!.kind;
      }
    }
    final recoveringRetries = _retryingIndices.isNotEmpty;

    _current = snapshot.copyWith(
      phase: recoveringRetries
          ? LearningGenerationTaskPhase.retryScheduled
          : LearningGenerationTaskPhase.running,
      runningChunkIndices: const {},
      failedChunkIndices: const {},
      clearFailure: !recoveringRetries,
      chunkCheckpoints: _sortedCheckpoints(),
      progress: _buildProgress(),
    );
    await _persist();
    _emit();

    if (cancelToken.isCancelled) {
      _cancelled = true;
      return control.interruptRequested
          ? await _finishInterrupted()
          : await _finishCancelled();
    }

    // Language anchoring: the first chunk ran alone (or completed on an
    // earlier run), so its extraction fixes the language for every later
    // chunk when the user did not pick one. Anchor before retry recovery so
    // a recovered extraction-time retry inherits chunk 0's language; anchor
    // again after chunk 0 (re)runs in case chunk 0 itself was the retrying
    // chunk. Legacy completed chunks keep anchoring from their draft.
    void anchorLanguage() {
      final first = _checkpoints[0];
      _fixedLanguage ??=
          first?.extraction?.language ??
          first?.reviewedDraft?.reviewed.language;
    }

    anchorLanguage();

    if (recoveringRetries) {
      await _recoverScheduledRetries();
      if (_cancelled) {
        return control.interruptRequested
            ? await _finishInterrupted()
            : await _finishCancelled();
      }
      if (_paused) {
        return _finishPaused();
      }
    }

    if (_pending.contains(0)) {
      await _runFirstChunk();
      if (_cancelled) {
        return control.interruptRequested
            ? await _finishInterrupted()
            : await _finishCancelled();
      }
      if (_paused) {
        return _finishPaused();
      }
    }

    anchorLanguage();

    final remaining = [
      for (final index in _pending)
        if (index != 0) index,
    ];
    if (remaining.isNotEmpty) {
      _cursor = 0;
      final workerCount = math.min(_concurrency, remaining.length);
      await Future.wait(List.generate(workerCount, (_) => _worker(remaining)));
    }

    if (_cancelled) {
      return control.interruptRequested
          ? await _finishInterrupted()
          : await _finishCancelled();
    }
    if (_paused) {
      return _finishPaused();
    }

    _activeIndices.clear();
    _retryingIndices.clear();
    _nextAutoRetryAt = null;
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.awaitingMerge,
      runningChunkIndices: const {},
      failedChunkIndices: const {},
      clearFailure: true,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
    return _current;
  }

  Future<void> _recoverScheduledRetries() async {
    final cycle = _RetryCycle();
    cycle.indices.addAll(_retryingIndices);
    cycle.coordinatorStarted = true;
    _retryCycle = cycle;
    _schedulingBlocked = true;
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.retryScheduled,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
    await _coordinateRetryCycle(cycle);
  }

  Future<void> _runFirstChunk() async {
    final index = 0;
    _activeIndices.add(index);
    _stageChunkIndex = index;
    _current = _current.copyWith(
      runningChunkIndices: {..._current.runningChunkIndices, index},
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
    if (_cancelled || _paused) {
      _activeIndices.remove(index);
      _notifyIdle();
      return;
    }

    try {
      await _runChunkPipeline(index);
      _activeIndices.remove(index);
      _current = _current.copyWith(
        runningChunkIndices: {..._current.runningChunkIndices}..remove(index),
        progress: _buildProgress(),
      );
      await _persist();
      _emit();
      _notifyIdle();
    } on _ChunkFailure catch (failure) {
      _activeIndices.remove(index);
      _current = _current.copyWith(
        runningChunkIndices: {..._current.runningChunkIndices}..remove(index),
      );
      _notifyIdle();
      await _handleFailure(index, failure);
    }
  }

  Future<void> _worker(List<int> remaining) async {
    while (true) {
      if (_cancelled || _paused) {
        return;
      }
      if (_schedulingBlocked) {
        final cycle = _retryCycle;
        if (cycle != null) {
          await cycle.done.future;
        }
        continue;
      }
      final index = _claim(remaining);
      if (index == null) {
        return;
      }

      _activeIndices.add(index);
      _stageChunkIndex = index;
      _current = _current.copyWith(
        runningChunkIndices: {..._current.runningChunkIndices, index},
        progress: _buildProgress(),
      );
      await _persist();
      _emit();

      try {
        await _runChunkPipeline(index);
        _activeIndices.remove(index);
        _current = _current.copyWith(
          runningChunkIndices: {..._current.runningChunkIndices}..remove(index),
          progress: _buildProgress(),
        );
        await _persist();
        _emit();
        _notifyIdle();
      } on _ChunkFailure catch (failure) {
        _activeIndices.remove(index);
        _current = _current.copyWith(
          runningChunkIndices: {..._current.runningChunkIndices}..remove(index),
        );
        _notifyIdle();
        await _handleFailure(index, failure);
      }
    }
  }

  int? _claim(List<int> remaining) {
    while (_cursor < remaining.length) {
      final index = remaining[_cursor++];
      final checkpoint = _checkpoints[index];
      if (checkpoint == null || checkpoint.reviewedDraft != null) {
        continue;
      }
      return index;
    }
    return null;
  }

  Future<void> _runChunkPipeline(int index) async {
    final chunk = _chunkByIndex[index];
    if (chunk == null) {
      throw LearningGenerationException(LearningGenerationFailureKind.unknown);
    }
    final checkpoint = _checkpoints[index]!;
    if (checkpoint.reviewedDraft != null) {
      return;
    }

    _rebuildGeneratedHeadwords();
    try {
      await _ensureExtraction(index, chunk);
      await _ensureWordDrafts(index, chunk);
      await _assembleChunkDraft(index);
    } on _StageFailure catch (stageFailure) {
      throw await _failStage(index, stageFailure);
    }
  }

  /// Rebuilds the cross-chunk dedup list from every completed chunk before
  /// this chunk is scheduled, so each extraction always sees the full set of
  /// already generated headwords instead of only the first chunk's.
  void _rebuildGeneratedHeadwords() {
    _generatedHeadwords = [
      for (final checkpoint in _sortedCheckpoints())
        if (checkpoint.reviewedDraft != null)
          for (final word in checkpoint.reviewedDraft!.reviewed.words)
            word.headword,
    ];
  }

  /// Extraction stage: pick the chunk's word list, then initialize the
  /// per-word checkpoints in extraction order, skipping words that duplicate
  /// headwords of already completed chunks (normalized).
  Future<void> _ensureExtraction(int index, LearningMaterialChunk chunk) async {
    var checkpoint = _checkpoints[index]!;
    if (checkpoint.extraction != null) {
      return;
    }

    // The saved extraction-repair context cannot be replayed through the
    // public generator API (repairDraft only resumes draft targets), so any
    // resume discards it and runs a fresh extraction below.
    if (checkpoint.extractRepair != null) {
      checkpoint = _replaceCheckpoint(
        index,
        _copyCheckpoint(
          checkpoint,
          clearExtractRepair: true,
          clearFailure: true,
          clearNextAutoRetryAt: true,
        ),
      );
      await _persist();
    }

    checkpoint = _replaceCheckpoint(
      index,
      _copyCheckpoint(
        checkpoint,
        extractAttempts: checkpoint.extractAttempts + 1,
      ),
    );
    await _persist();

    final extraction = await _runGeneratorCall(
      index: index,
      initialStage: LearningGenerationStage.extracting,
      call: (stage) => generator.extractWords(
        chunk: chunk,
        fixedLanguage: _fixedLanguage,
        generatedHeadwords: _generatedHeadwords,
        cancelToken: cancelToken,
        onStage: stage.call,
        onCall: _observer(
          primaryCategory: GenerationCallCategory.extraction,
          repairCategory: GenerationCallCategory.extractionRepair,
        ),
        onRepairCheckpoint: (repair) => _recordExtractRepair(index, repair),
      ),
    );

    checkpoint = _checkpoints[index]!;
    _replaceCheckpoint(
      index,
      _copyCheckpoint(
        checkpoint,
        extraction: extraction,
        wordStates: _initialWordStates(extraction),
        clearExtractRepair: true,
        clearFailure: true,
        clearNextAutoRetryAt: true,
      ),
    );
    await _persist();
  }

  List<GenerationWordCheckpoint> _initialWordStates(WordExtraction extraction) {
    final seen = <String>{
      for (final headword in _generatedHeadwords) _normalizeHeadword(headword),
    }..remove('');
    final states = <GenerationWordCheckpoint>[];
    for (final word in extraction.words) {
      final normalized = _normalizeHeadword(word.headword);
      if (normalized.isEmpty || !seen.add(normalized)) {
        continue;
      }
      states.add(GenerationWordCheckpoint(word: word));
    }
    return states;
  }

  /// Word stage: sequentially generate and review every not-yet-reviewed
  /// word, persisting the checkpoint after each successful step so a crash
  /// resumes from the first `reviewed == null` word without re-extracting.
  Future<void> _ensureWordDrafts(int index, LearningMaterialChunk chunk) async {
    while (true) {
      final wordIndex = _checkpoints[index]!.wordStates.indexWhere(
        (state) => state.reviewed == null,
      );
      if (wordIndex < 0) {
        return;
      }
      await _processWord(index, chunk, wordIndex);
    }
  }

  Future<void> _processWord(
    int index,
    LearningMaterialChunk chunk,
    int wordIndex,
  ) async {
    var word = _checkpoints[index]!.wordStates[wordIndex];

    // The repair-resume budget counts the repair resumes of the word that is
    // currently being processed, so it resets for every word that starts
    // without a saved repair context.
    if (word.repair == null && _checkpoints[index]!.repairAttempts != 0) {
      _replaceCheckpoint(
        index,
        _copyCheckpoint(_checkpoints[index]!, repairAttempts: 0),
      );
      await _persist();
    }
    word = _checkpoints[index]!.wordStates[wordIndex];

    if (word.initial == null) {
      var repair = word.repair;
      if (repair?.target == ChunkRepairTarget.generation &&
          _checkpoints[index]!.repairAttempts >= _maxResumeRepairAttempts) {
        // Same poisoned-context fallback as the draft flow: drop the exhausted
        // repair context and generate the word fresh below; the attempt
        // counters keep the full history.
        _setWordState(
          index,
          wordIndex,
          (state) => state.copyWith(
            clearRepair: true,
            clearFailure: true,
            clearNextAutoRetryAt: true,
          ),
        );
        await _persist();
        repair = null;
      }
      if (repair?.target == ChunkRepairTarget.generation) {
        _replaceCheckpoint(
          index,
          _copyCheckpoint(
            _checkpoints[index]!,
            repairAttempts: _checkpoints[index]!.repairAttempts + 1,
          ),
        );
        await _persist();
        final repaired = await _runGeneratorCall(
          index: index,
          wordIndex: wordIndex,
          initialStage: LearningGenerationStage.repairing,
          call: (stage) => generator.repairDraft(
            chunk: chunk,
            repair: repair!,
            fixedLanguage: _fixedLanguage,
            cancelToken: cancelToken,
            onStage: stage.call,
            onCall: _observer(
              primaryCategory: GenerationCallCategory.wordGenerationRepair,
            ),
          ),
        );
        _setWordState(
          index,
          wordIndex,
          (state) => state.copyWith(
            initial: repaired.words.single,
            clearRepair: true,
            clearFailure: true,
            clearNextAutoRetryAt: true,
          ),
        );
        await _persist();
      } else {
        _replaceCheckpoint(
          index,
          _copyCheckpoint(
            _checkpoints[index]!,
            generationAttempts: _checkpoints[index]!.generationAttempts + 1,
            wordStates: _wordStatesWithGenerationAttempt(
              _checkpoints[index]!,
              wordIndex,
            ),
          ),
        );
        await _persist();
        final draft = await _runGeneratorCall(
          index: index,
          wordIndex: wordIndex,
          initialStage: LearningGenerationStage.generating,
          call: (stage) => generator.generateWordDraft(
            chunk: chunk,
            word: word.word,
            fixedLanguage: _fixedLanguage,
            cancelToken: cancelToken,
            onStage: stage.call,
            onCall: _observer(
              primaryCategory: GenerationCallCategory.wordGeneration,
              repairCategory: GenerationCallCategory.wordGenerationRepair,
            ),
            onRepairCheckpoint: (repair) {
              stage.call(LearningGenerationStage.repairing);
              _recordWordRepair(index, wordIndex, repair);
            },
          ),
        );
        _setWordState(
          index,
          wordIndex,
          (state) => state.copyWith(
            initial: draft,
            clearRepair: true,
            clearFailure: true,
            clearNextAutoRetryAt: true,
          ),
        );
        await _persist();
      }
    }

    var repair = _checkpoints[index]!.wordStates[wordIndex].repair;
    if (repair?.target == ChunkRepairTarget.wordReview &&
        _checkpoints[index]!.repairAttempts >= _maxResumeRepairAttempts) {
      _setWordState(
        index,
        wordIndex,
        (state) => state.copyWith(
          clearRepair: true,
          clearFailure: true,
          clearNextAutoRetryAt: true,
        ),
      );
      await _persist();
      repair = null;
    }
    if (repair?.target == ChunkRepairTarget.wordReview) {
      _replaceCheckpoint(
        index,
        _copyCheckpoint(
          _checkpoints[index]!,
          repairAttempts: _checkpoints[index]!.repairAttempts + 1,
        ),
      );
      await _persist();
      final repaired = await _runGeneratorCall(
        index: index,
        wordIndex: wordIndex,
        initialStage: LearningGenerationStage.repairing,
        call: (stage) => generator.repairDraft(
          chunk: chunk,
          repair: repair!,
          fixedLanguage: _fixedLanguage,
          cancelToken: cancelToken,
          onStage: stage.call,
          onCall: _observer(
            primaryCategory: GenerationCallCategory.reviewRepair,
          ),
        ),
      );
      _setWordState(
        index,
        wordIndex,
        (state) => state.copyWith(
          reviewed: repaired.words.single,
          clearRepair: true,
          clearFailure: true,
          clearNextAutoRetryAt: true,
        ),
      );
      await _persist();
    } else {
      final initial = _checkpoints[index]!.wordStates[wordIndex].initial;
      if (initial == null) {
        throw _StageFailure(
          error: LearningGenerationException(
            LearningGenerationFailureKind.unknown,
          ),
          stage: LearningGenerationStage.generating,
        );
      }
      _replaceCheckpoint(
        index,
        _copyCheckpoint(
          _checkpoints[index]!,
          reviewAttempts: _checkpoints[index]!.reviewAttempts + 1,
        ),
      );
      await _persist();
      final reviewed = await _runGeneratorCall(
        index: index,
        wordIndex: wordIndex,
        initialStage: LearningGenerationStage.reviewing,
        call: (stage) => generator.reviewWord(
          chunk: chunk,
          word: initial,
          cancelToken: cancelToken,
          onStage: stage.call,
          onCall: _observer(
            primaryCategory: GenerationCallCategory.manualWordReview,
            repairCategory: GenerationCallCategory.reviewRepair,
          ),
          onRepairCheckpoint: (repair) {
            stage.call(LearningGenerationStage.repairing);
            _recordWordRepair(index, wordIndex, repair);
          },
        ),
      );
      _setWordState(
        index,
        wordIndex,
        (state) => state.copyWith(
          reviewed: reviewed,
          clearRepair: true,
          clearFailure: true,
          clearNextAutoRetryAt: true,
        ),
      );
      await _persist();
    }
  }

  /// Assembly stage: build the chunk draft locally from the per-word states,
  /// in extraction order, and store it as the segment-completion marker
  /// (unchanged `reviewedDraft != null` predicate).
  Future<void> _assembleChunkDraft(int index) async {
    final checkpoint = _checkpoints[index]!;
    final extraction = checkpoint.extraction;
    if (extraction == null) {
      throw _StageFailure(
        error: LearningGenerationException(
          LearningGenerationFailureKind.unknown,
        ),
        stage: LearningGenerationStage.generating,
      );
    }
    final reviewedWords = <ChunkWordDraft>[];
    final initialWords = <ChunkWordDraft>[];
    for (final state in checkpoint.wordStates) {
      final reviewed = state.reviewed;
      if (reviewed == null) {
        throw _StageFailure(
          error: LearningGenerationException(
            LearningGenerationFailureKind.unknown,
          ),
          stage: LearningGenerationStage.reviewing,
        );
      }
      reviewedWords.add(reviewed);
      // A word that produced no pre-review draft falls back to its reviewed
      // one, so the initial assembly always mirrors the reviewed word count.
      initialWords.add(state.initial ?? reviewed);
    }
    final reviewed = ChunkDraft(
      title: extraction.title,
      description: extraction.description,
      language: extraction.language,
      words: reviewedWords,
    );
    final initial = ChunkDraft(
      title: extraction.title,
      description: extraction.description,
      language: extraction.language,
      words: initialWords,
    );
    _replaceCheckpoint(
      index,
      _copyCheckpoint(
        checkpoint,
        reviewedDraft: ReviewedChunkDraft(initial: initial, reviewed: reviewed),
        wordStates: [
          for (final state in checkpoint.wordStates)
            state.copyWith(clearFailure: true, clearNextAutoRetryAt: true),
        ],
        clearFailure: true,
        clearNextAutoRetryAt: true,
      ),
    );
    await _persist();
    _stage = LearningGenerationStage.generating;
    _emit();
  }

  /// Persists a failed generator call on the right checkpoint (the word for
  /// word-level failures, the chunk for extraction-stage ones) and returns
  /// the failure the retry machinery acts on.
  Future<_ChunkFailure> _failStage(
    int index,
    _StageFailure stageFailure,
  ) async {
    final error = stageFailure.error;
    if (error.kind == LearningGenerationFailureKind.cancelled ||
        cancelToken.isCancelled) {
      return const _ChunkFailure.cancelled();
    }
    final failure = GenerationFailure.fromKind(
      error.kind,
      stage: stageFailure.stage,
      chunkIndex: index,
      requestDefinitelyNotSent: error.requestDefinitelyNotSent,
      issues: error.issues,
    );
    final checkpoint = _checkpoints[index]!;
    final wordIndex = stageFailure.wordIndex;
    final usedRetries = wordIndex == null
        ? checkpoint.extractNetworkAutoRetriesUsed
        : checkpoint.wordStates[wordIndex].networkAutoRetriesUsed;
    _replaceCheckpoint(
      index,
      _copyCheckpoint(
        checkpoint,
        failure: failure,
        clearNextAutoRetryAt: true,
        wordStates: wordIndex == null
            ? checkpoint.wordStates
            : [
                for (var i = 0; i < checkpoint.wordStates.length; i++)
                  i == wordIndex
                      ? checkpoint.wordStates[i].copyWith(
                          failure: failure,
                          clearNextAutoRetryAt: true,
                        )
                      : checkpoint.wordStates[i],
              ],
      ),
    );
    await _persist();
    _emit();
    final canRetry =
        failure.isAutoRetryEligible &&
        snapshot.retryPolicy.canAutoRetry(
          usedRetries: usedRetries,
          requestDefinitelyNotSent: failure.requestDefinitelyNotSent,
        ) &&
        !control.stopAutoRetryRequested;
    return _ChunkFailure(
      kind: error.kind,
      failure: failure,
      autoRetryEligible: canRetry,
      wordIndex: wordIndex,
    );
  }

  /// Runs one generator call with stage tracking, and converts every failure
  /// into a [_StageFailure] that names the stage (and word) it belonged to.
  Future<T> _runGeneratorCall<T>({
    required int index,
    required LearningGenerationStage initialStage,
    int? wordIndex,
    required Future<T> Function(_StageTracker stage) call,
  }) async {
    final stage = _StageTracker(initialStage, (next) => _onStage(index, next));
    try {
      return await call(stage);
    } on LearningGenerationException catch (error) {
      throw _StageFailure(
        error: error,
        stage: stage.stage,
        wordIndex: wordIndex,
      );
    } catch (_) {
      throw _StageFailure(
        error: LearningGenerationException(
          cancelToken.isCancelled
              ? LearningGenerationFailureKind.cancelled
              : LearningGenerationFailureKind.unknown,
        ),
        stage: stage.stage,
        wordIndex: wordIndex,
      );
    }
  }

  GenerationChunkCheckpoint _setWordState(
    int index,
    int wordIndex,
    GenerationWordCheckpoint Function(GenerationWordCheckpoint state) update,
  ) {
    final checkpoint = _checkpoints[index]!;
    final states = List<GenerationWordCheckpoint>.of(checkpoint.wordStates);
    states[wordIndex] = update(states[wordIndex]);
    return _replaceCheckpoint(
      index,
      _copyCheckpoint(checkpoint, wordStates: states),
    );
  }

  List<GenerationWordCheckpoint> _wordStatesWithGenerationAttempt(
    GenerationChunkCheckpoint checkpoint,
    int wordIndex,
  ) {
    final states = List<GenerationWordCheckpoint>.of(checkpoint.wordStates);
    states[wordIndex] = states[wordIndex].copyWith(
      attempts: states[wordIndex].attempts + 1,
    );
    return states;
  }

  void _recordExtractRepair(int index, ChunkRepairCheckpoint repair) {
    _accumulateValidationIssues(repair.errors);
    final checkpoint = _checkpoints[index]!;
    _replaceCheckpoint(
      index,
      _copyCheckpoint(checkpoint, extractRepair: repair),
    );
  }

  void _recordWordRepair(
    int index,
    int wordIndex,
    ChunkRepairCheckpoint repair,
  ) {
    _accumulateValidationIssues(repair.errors);
    _setWordState(index, wordIndex, (state) => state.copyWith(repair: repair));
  }

  /// Adds the decoder errors behind one repair to the redacted tally that is
  /// exported through diagnostics. Only fixed category labels are kept.
  void _accumulateValidationIssues(List<LearningValidationError> errors) {
    if (errors.isEmpty) {
      return;
    }
    _current = _current.copyWith(
      validationIssueCounts: _current.validationIssueCounts.record(errors),
    );
  }

  static String _normalizeHeadword(String headword) {
    return headword.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  List<GenerationWordCheckpoint> _wordStatesWithoutRetryTimes(
    List<GenerationWordCheckpoint> states, {
    bool clearFailure = false,
  }) {
    if (!clearFailure &&
        states.every((state) => state.nextAutoRetryAt == null)) {
      return states;
    }
    return [
      for (final state in states)
        state.copyWith(clearNextAutoRetryAt: true, clearFailure: clearFailure),
    ];
  }

  void _onStage(int index, LearningGenerationStage stage) {
    _stage = stage;
    _stageChunkIndex = index;
    _emit();
  }

  StructuredLlmCallObserver _observer({
    required GenerationCallCategory primaryCategory,
    GenerationCallCategory? repairCategory,
  }) {
    var primaryCalls = 0;
    return (kind) {
      if (kind == StructuredLlmCallKind.jsonOnlyFallback) {
        _incrementCall(GenerationCallCategory.compatibilityFallback);
        return;
      }
      primaryCalls++;
      _incrementCall(
        primaryCalls == 1
            ? primaryCategory
            : (repairCategory ?? primaryCategory),
      );
    };
  }

  void _incrementCall(GenerationCallCategory category) {
    _current = _current.copyWith(
      callCounts: _current.callCounts.increment(category),
    );
  }

  Future<void> _handleFailure(int index, _ChunkFailure failure) async {
    if (failure.cancelled) {
      _cancelled = true;
      _schedulingBlocked = true;
      return;
    }
    if (_cancelled) {
      return;
    }
    if (_paused) {
      _current = _current.copyWith(
        failedChunkIndices: {..._current.failedChunkIndices, index},
        failureKind: _failureKind ?? failure.kind,
        progress: _buildProgress(),
      );
      await _persist();
      _emit();
      return;
    }
    if (failure.autoRetryEligible) {
      await _scheduleAutomaticRetry(index, failure);
      return;
    }
    _paused = true;
    _schedulingBlocked = true;
    _failureKind = failure.kind;
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.paused,
      failedChunkIndices: {..._current.failedChunkIndices, index},
      failureKind: failure.kind,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
  }

  Future<void> _scheduleAutomaticRetry(int index, _ChunkFailure failure) async {
    final cycle = _retryCycle ??= _RetryCycle();
    cycle.indices.add(index);
    _schedulingBlocked = true;
    _retryingIndices.add(index);
    final checkpoint = _checkpoints[index]!;
    final nextRetryAt = DateTime.now().toUtc().add(
      snapshot.retryPolicy.retryDelay,
    );
    final failureDetail = failure.failure!;
    _nextAutoRetryAt = _earliest(_nextAutoRetryAt, nextRetryAt);
    // The auto-retry budget is per word in the two-stage flow and
    // segment-level for the extraction call; the chunk-level fields stay as
    // the persisted retry-cycle bookkeeping either way.
    final wordIndex = failure.wordIndex;
    _replaceCheckpoint(
      index,
      _copyCheckpoint(
        checkpoint,
        extractNetworkAutoRetriesUsed: wordIndex == null
            ? checkpoint.extractNetworkAutoRetriesUsed + 1
            : null,
        wordStates: wordIndex == null
            ? checkpoint.wordStates
            : [
                for (var i = 0; i < checkpoint.wordStates.length; i++)
                  i == wordIndex
                      ? checkpoint.wordStates[i].copyWith(
                          networkAutoRetriesUsed:
                              checkpoint.wordStates[i].networkAutoRetriesUsed +
                              1,
                          failure: failureDetail,
                          nextAutoRetryAt: nextRetryAt,
                        )
                      : checkpoint.wordStates[i],
              ],
        failure: failureDetail,
        nextAutoRetryAt: nextRetryAt,
      ),
    );
    _stage = failureDetail.stage;
    _stageChunkIndex = index;
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.retryScheduled,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();

    if (!cycle.coordinatorStarted) {
      cycle.coordinatorStarted = true;
      await _coordinateRetryCycle(cycle);
    } else {
      await cycle.done.future;
    }
  }

  Future<void> _coordinateRetryCycle(_RetryCycle cycle) async {
    try {
      while (!_cancelled && !_paused) {
        await _waitForIdle();
        if (_cancelled) {
          return;
        }
        if (_paused) {
          break;
        }
        _pruneSatisfiedRetries();
        if (_retryingIndices.isEmpty) {
          break;
        }
        final deadline = _nextRetryDeadline();
        if (deadline == null) {
          await _pauseForUnreadableRetryState();
          break;
        }
        final result = await _waitForRetryDeadline(deadline);
        if (_cancelled) {
          return;
        }
        if (_paused) {
          break;
        }
        if (result == _RetryWaitResult.cancelled || cancelToken.isCancelled) {
          _cancelled = true;
          _schedulingBlocked = true;
          return;
        }
        if (result == _RetryWaitResult.stopped ||
            control.stopAutoRetryRequested) {
          await _pauseForStoppedRetry();
          return;
        }

        final due = _dueRetries(DateTime.now().toUtc());
        for (final index in due) {
          await _retryScheduledChunk(index);
          if (_cancelled || _paused) {
            break;
          }
        }
      }

      if (!_cancelled && !_paused) {
        _clearRetryState(keepFailure: false);
        _schedulingBlocked = false;
        _current = _current.copyWith(
          phase: LearningGenerationTaskPhase.running,
          progress: _buildProgress(),
        );
        await _persist();
        _emit();
      }
    } finally {
      if (identical(_retryCycle, cycle)) {
        _retryCycle = null;
      }
      if (!cycle.done.isCompleted) {
        cycle.done.complete();
      }
    }
  }

  Future<void> _retryScheduledChunk(int index) async {
    if (_cancelled || _paused) {
      return;
    }
    final checkpoint = _checkpoints[index];
    if (checkpoint == null || checkpoint.reviewedDraft != null) {
      _retryingIndices.remove(index);
      _nextAutoRetryAt = _nextRetryDeadline();
      return;
    }
    final failure = checkpoint.failure;
    if (failure == null) {
      _retryingIndices.remove(index);
      _nextAutoRetryAt = _nextRetryDeadline();
      return;
    }

    _incrementCall(GenerationCallCategory.networkRetry);
    _activeIndices.add(index);
    _stage = failure.stage;
    _stageChunkIndex = index;
    _nextAutoRetryAt = _nextRetryDeadline(exclude: index);
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.running,
      runningChunkIndices: {..._current.runningChunkIndices, index},
      progress: _buildProgress(),
    );
    await _persist();
    _emit();

    try {
      await _runChunkPipeline(index);
      _activeIndices.remove(index);
      _retryingIndices.remove(index);
      _nextAutoRetryAt = _nextRetryDeadline();
      _current = _current.copyWith(
        runningChunkIndices: {..._current.runningChunkIndices}..remove(index),
        progress: _buildProgress(),
      );
      await _persist();
      _emit();
      _notifyIdle();
    } on _ChunkFailure catch (chunkFailure) {
      _activeIndices.remove(index);
      _notifyIdle();
      if (chunkFailure.cancelled) {
        _cancelled = true;
        _schedulingBlocked = true;
        return;
      }
      final pausedIndices = {..._retryingIndices};
      _paused = true;
      _schedulingBlocked = true;
      _failureKind = chunkFailure.kind;
      _clearRetryState(keepFailure: true);
      _current = _current.copyWith(
        phase: LearningGenerationTaskPhase.paused,
        failedChunkIndices: {
          ..._current.failedChunkIndices,
          ...pausedIndices,
          index,
        },
        failureKind: chunkFailure.kind,
        progress: _buildProgress(),
      );
      await _persist();
      _emit();
    }
  }

  Future<void> _pauseForStoppedRetry() async {
    final pausedIndices = {..._retryingIndices};
    _paused = true;
    _schedulingBlocked = true;
    _failureKind = _failureKindFor(pausedIndices);
    _clearRetryState(keepFailure: true);
    // Stopping auto retry persists the disabled policy, so later manual
    // retries stay manual until the user explicitly turns auto retry on.
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.paused,
      failedChunkIndices: {..._current.failedChunkIndices, ...pausedIndices},
      failureKind: _failureKind,
      retryPolicy: _current.retryPolicy.copyWith(
        networkAutoRetryEnabled: false,
      ),
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
  }

  Future<void> _pauseForUnreadableRetryState() async {
    final pausedIndices = {..._retryingIndices};
    _paused = true;
    _schedulingBlocked = true;
    _failureKind =
        _failureKindFor(pausedIndices) ?? LearningGenerationFailureKind.unknown;
    _clearRetryState(keepFailure: true);
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.paused,
      failedChunkIndices: {..._current.failedChunkIndices, ...pausedIndices},
      failureKind: _failureKind,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
  }

  void _pruneSatisfiedRetries() {
    _retryingIndices.removeWhere((index) {
      final checkpoint = _checkpoints[index];
      return checkpoint == null ||
          checkpoint.reviewedDraft != null ||
          checkpoint.failure == null;
    });
    _nextAutoRetryAt = _nextRetryDeadline();
  }

  DateTime? _nextRetryDeadline({int? exclude}) {
    DateTime? earliest;
    for (final index in _retryingIndices) {
      if (index == exclude) {
        continue;
      }
      final retryAt = _checkpoints[index]?.nextAutoRetryAt;
      if (retryAt != null) {
        earliest = _earliest(earliest, retryAt);
      }
    }
    return earliest;
  }

  List<int> _dueRetries(DateTime now) {
    final due = <int>[
      for (final index in _retryingIndices)
        if (_checkpoints[index]?.nextAutoRetryAt case final retryAt?
            when !retryAt.isAfter(now))
          index,
    ]..sort();
    return due;
  }

  Future<_RetryWaitResult> _waitForRetryDeadline(DateTime deadline) {
    if (cancelToken.isCancelled) {
      return Future<_RetryWaitResult>.value(_RetryWaitResult.cancelled);
    }
    if (control.stopAutoRetryRequested) {
      return Future<_RetryWaitResult>.value(_RetryWaitResult.stopped);
    }
    final remaining = deadline.difference(DateTime.now().toUtc());
    if (remaining <= Duration.zero) {
      return Future<_RetryWaitResult>.value(_RetryWaitResult.retried);
    }
    final retried = Future<void>.delayed(remaining)
        .then((_) => _RetryWaitResult.retried);
    final stopped = control.stopAutoRetry.then((_) => _RetryWaitResult.stopped);
    final cancelled = cancelToken.whenCancel.then(
      (_) => _RetryWaitResult.cancelled,
    );
    return Future.any([retried, stopped, cancelled]);
  }

  Future<void> _waitForIdle() {
    if (_activeIndices.isEmpty) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _idleWaiters.add(completer);
    return completer.future;
  }

  final List<Completer<void>> _idleWaiters = [];

  void _notifyIdle() {
    if (_activeIndices.isNotEmpty) {
      return;
    }
    for (final waiter in _idleWaiters) {
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
    _idleWaiters.clear();
  }

  LearningGenerationFailureKind? _failureKindFor(Iterable<int> indices) {
    for (final index in indices) {
      final failure = _checkpoints[index]?.failure;
      if (failure != null) {
        return failure.kind;
      }
    }
    return _failureKind;
  }

  void _clearRetryState({required bool keepFailure, int? exclude}) {
    for (final index in _retryingIndices.toList(growable: false)) {
      if (index == exclude) {
        continue;
      }
      final checkpoint = _checkpoints[index];
      if (checkpoint != null) {
        _replaceCheckpoint(
          index,
          _copyCheckpoint(
            checkpoint,
            clearFailure: !keepFailure,
            clearNextAutoRetryAt: true,
            wordStates: _wordStatesWithoutRetryTimes(
              checkpoint.wordStates,
              clearFailure: !keepFailure,
            ),
          ),
        );
      }
    }
    _retryingIndices.clear();
    _nextAutoRetryAt = null;
  }

  /// Persists a graceful platform interruption as a resumable checkpoint.
  ///
  /// A pending automatic-retry wait keeps its persisted deadline (and the
  /// `retryScheduled` phase) so a restart resumes the wait; every other
  /// interruption pauses the task with its completed chunks intact.
  Future<LearningGenerationTaskSnapshot> _finishInterrupted() async {
    _activeIndices.clear();
    final pendingRetryWait =
        _retryingIndices.isNotEmpty &&
        _retryingIndices.any((index) {
          final checkpoint = _checkpoints[index];
          return checkpoint?.failure != null &&
              checkpoint?.nextAutoRetryAt != null;
        });
    if (!pendingRetryWait) {
      _retryingIndices.clear();
      _nextAutoRetryAt = null;
      _clearPersistedRetryTimes();
    }
    _schedulingBlocked = true;
    _current = _current.copyWith(
      phase: pendingRetryWait
          ? LearningGenerationTaskPhase.retryScheduled
          : LearningGenerationTaskPhase.paused,
      runningChunkIndices: const {},
      clearFailure: !pendingRetryWait,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
    return _current;
  }

  Future<LearningGenerationTaskSnapshot> _finishCancelled() async {
    _activeIndices.clear();
    _retryingIndices.clear();
    _nextAutoRetryAt = null;
    _clearPersistedRetryTimes();
    _schedulingBlocked = true;
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.cancelled,
      runningChunkIndices: const {},
      failureKind: LearningGenerationFailureKind.cancelled,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
    return _current;
  }

  Future<LearningGenerationTaskSnapshot> _finishPaused() async {
    _activeIndices.clear();
    _retryingIndices.clear();
    _nextAutoRetryAt = null;
    _clearPersistedRetryTimes();
    _current = _current.copyWith(
      phase: LearningGenerationTaskPhase.paused,
      runningChunkIndices: const {},
      failureKind: _failureKind,
      progress: _buildProgress(),
    );
    await _persist();
    _emit();
    return _current;
  }

  void _clearPersistedRetryTimes() {
    for (final checkpoint in _checkpoints.values.toList(growable: false)) {
      final hasRetryTime =
          checkpoint.nextAutoRetryAt != null ||
          checkpoint.wordStates.any((word) => word.nextAutoRetryAt != null);
      if (!hasRetryTime) {
        continue;
      }
      _replaceCheckpoint(
        checkpoint.index,
        _copyCheckpoint(
          checkpoint,
          clearNextAutoRetryAt: true,
          wordStates: _wordStatesWithoutRetryTimes(checkpoint.wordStates),
        ),
      );
    }
  }

  GenerationChunkCheckpoint _replaceCheckpoint(
    int index,
    GenerationChunkCheckpoint checkpoint,
  ) {
    _checkpoints[index] = checkpoint;
    _current = _current.copyWith(
      chunkCheckpoints: _sortedCheckpoints(),
      progress: _buildProgress(),
    );
    return checkpoint;
  }

  GenerationChunkCheckpoint _copyCheckpoint(
    GenerationChunkCheckpoint checkpoint, {
    ChunkDraft? initialDraft,
    ReviewedChunkDraft? reviewedDraft,
    ChunkRepairCheckpoint? repair,
    bool clearRepair = false,
    int? generationAttempts,
    int? reviewAttempts,
    int? repairAttempts,
    int? networkAutoRetriesUsed,
    GenerationFailure? failure,
    bool clearFailure = false,
    DateTime? nextAutoRetryAt,
    bool clearNextAutoRetryAt = false,
    WordExtraction? extraction,
    List<GenerationWordCheckpoint>? wordStates,
    int? extractAttempts,
    int? extractNetworkAutoRetriesUsed,
    ChunkRepairCheckpoint? extractRepair,
    bool clearExtractRepair = false,
  }) {
    return GenerationChunkCheckpoint(
      index: checkpoint.index,
      initialDraft: initialDraft ?? checkpoint.initialDraft,
      reviewedDraft: reviewedDraft ?? checkpoint.reviewedDraft,
      repair: clearRepair ? null : (repair ?? checkpoint.repair),
      generationAttempts: generationAttempts ?? checkpoint.generationAttempts,
      reviewAttempts: reviewAttempts ?? checkpoint.reviewAttempts,
      repairAttempts: repairAttempts ?? checkpoint.repairAttempts,
      networkAutoRetriesUsed:
          networkAutoRetriesUsed ?? checkpoint.networkAutoRetriesUsed,
      failure: clearFailure ? null : (failure ?? checkpoint.failure),
      nextAutoRetryAt: clearNextAutoRetryAt
          ? null
          : (nextAutoRetryAt ?? checkpoint.nextAutoRetryAt),
      extraction: extraction ?? checkpoint.extraction,
      wordStates: wordStates ?? checkpoint.wordStates,
      extractAttempts: extractAttempts ?? checkpoint.extractAttempts,
      extractNetworkAutoRetriesUsed:
          extractNetworkAutoRetriesUsed ??
          checkpoint.extractNetworkAutoRetriesUsed,
      extractRepair: clearExtractRepair
          ? null
          : (extractRepair ?? checkpoint.extractRepair),
    );
  }

  List<GenerationChunkCheckpoint> _sortedCheckpoints() {
    final values = _checkpoints.values.toList(growable: false)
      ..sort((left, right) => left.index.compareTo(right.index));
    return values;
  }

  LearningGenerationTaskProgress _buildProgress() {
    final completed = _checkpoints.values
        .where((checkpoint) => checkpoint.reviewedDraft != null)
        .length;
    // Word totals only count chunks whose extraction has landed: chunks that
    // have not run the extraction call yet have no word list, so including
    // them would show a total the run can never reach. The total uses the
    // scheduled wordStates (dedup already applied), never the raw extraction
    // word list, or duplicated headwords would leave progress below 100%.
    var totalWords = 0;
    var completedWords = 0;
    for (final checkpoint in _checkpoints.values) {
      if (checkpoint.extraction != null) {
        totalWords += checkpoint.wordStates.length;
      }
      for (final state in checkpoint.wordStates) {
        if (state.reviewed != null) {
          completedWords++;
        }
      }
    }
    final current = _currentChunkIndex();
    return LearningGenerationTaskProgress(
      completedChunks: completed,
      totalChunks: snapshot.chunks.length,
      activeChunks: _activeIndices.length,
      stage: _stage,
      currentChunkIndex: current,
      retryingChunks: Set<int>.unmodifiable(_retryingIndices),
      completedWords: completedWords,
      totalWords: totalWords,
      nextAutoRetryAt: _nextAutoRetryAt,
    );
  }

  int? _currentChunkIndex() {
    final staged = _stageChunkIndex;
    if (staged != null &&
        (_activeIndices.contains(staged) ||
            _retryingIndices.contains(staged))) {
      return staged;
    }
    if (_retryingIndices.isNotEmpty) {
      return _retryingIndices.reduce(math.min);
    }
    if (_activeIndices.isNotEmpty) {
      return _activeIndices.reduce(math.min);
    }
    return null;
  }

  void _emit() {
    final progress = _buildProgress();
    _current = _current.copyWith(progress: progress);
    onPhase?.call(_current.phase);
    onProgress(progress);
  }

  Future<void> _persist() {
    final value = _current;
    _writeChain = _writeChain.then((_) => store.writeSnapshot(value));
    return _writeChain;
  }

  static DateTime _earliest(DateTime? current, DateTime next) {
    if (current == null || next.isBefore(current)) {
      return next;
    }
    return current;
  }
}

enum _RetryWaitResult { retried, stopped, cancelled }

class _RetryCycle {
  final Set<int> indices = <int>{};
  final Completer<void> done = Completer<void>();
  bool coordinatorStarted = false;
}

class _ChunkFailure implements Exception {
  const _ChunkFailure({
    required this.kind,
    required this.failure,
    this.autoRetryEligible = false,
    this.wordIndex,
  }) : cancelled = false;

  const _ChunkFailure.cancelled()
    : kind = LearningGenerationFailureKind.cancelled,
      failure = null,
      autoRetryEligible = false,
      wordIndex = null,
      cancelled = true;

  final LearningGenerationFailureKind kind;
  final GenerationFailure? failure;
  final bool autoRetryEligible;

  /// Word index when the failure belongs to one word of the two-stage flow;
  /// null for extraction-stage (segment-level) failures.
  final int? wordIndex;
  final bool cancelled;
}

/// Wraps the stage callbacks of one generator call so a failure record can
/// name the stage that was active when the call failed.
class _StageTracker {
  _StageTracker(this.stage, this._report);

  LearningGenerationStage stage;

  final void Function(LearningGenerationStage stage) _report;

  void call(LearningGenerationStage stage) {
    this.stage = stage;
    _report(stage);
  }
}

/// A failed generator call tagged with its stage and word (when word-level),
/// so the failure lands on the right checkpoint.
class _StageFailure implements Exception {
  const _StageFailure({
    required this.error,
    required this.stage,
    this.wordIndex,
  });

  final LearningGenerationException error;
  final LearningGenerationStage stage;
  final int? wordIndex;
}
