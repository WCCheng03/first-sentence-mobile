import 'package:dio/dio.dart';

import '../../../core/io/device_file_gateway.dart';
import '../../local_ai/domain/structured_llm_models.dart';
import '../data/learning_material_generator.dart';
import '../data/learning_material_reader.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_chunker.dart';
import 'learning_generation_chunk_scheduler.dart';
import 'learning_generation_task_models.dart';
import 'learning_generation_task_store.dart';

/// Runs the source-reading and per-chunk generation stages away from the UI.
///
/// The runner only persists encrypted task data. It never opens the library
/// database, reads provider configuration, or reveals an API key in a snapshot.
class LearningGenerationTaskRunner {
  LearningGenerationTaskRunner({
    required this.store,
    required this.reader,
    required this.chunker,
    required this.scheduler,
    required this.generatorFactory,
    required this.apiKeyReader,
  });

  final LearningGenerationTaskStore store;
  final LearningMaterialReader reader;
  final LearningMaterialChunker chunker;
  final LearningGenerationChunkScheduler scheduler;
  final LearningMaterialGenerator Function(
    LearningGenerationTaskModelSnapshot model,
    String? apiKey,
    StructuredOutputModeCache outputModes,
  )
  generatorFactory;
  final Future<String?> Function(LearningGenerationTaskModelSnapshot model)
  apiKeyReader;

  Future<LearningGenerationTaskSnapshot> run({
    required LearningGenerationTaskSnapshot snapshot,
    required LearningGenerationTaskControl control,
    required void Function(LearningGenerationTaskProgress) onProgress,
    required CancelToken cancelToken,
    void Function(LearningGenerationTaskPhase phase)? onPhase,
  }) async {
    final persisted = await store.readSnapshot();
    var current = persisted != null && persisted.taskId == snapshot.taskId
        ? persisted
        : snapshot;
    if (persisted == null || persisted.taskId != snapshot.taskId) {
      await store.writeSnapshot(current);
    }

    if (_isSettled(current)) {
      return current;
    }
    if (cancelToken.isCancelled) {
      return await _cancelOutcome(
        current,
        control: control,
        cancelToken: cancelToken,
      );
    }

    try {
      var chunks = current.chunks;
      if (chunks.isEmpty) {
        var source = current.source;
        if (source == null) {
          final bytes = await store.readSourceBytes(current.taskId);
          final fileName = current.sourceFileName ?? snapshot.sourceFileName;
          if (bytes == null || fileName == null || fileName.trim().isEmpty) {
            return await _saveFailure(
              current,
              bytes == null
                  ? LearningGenerationFailureKind.unknown
                  : LearningGenerationFailureKind.unsupportedFile,
            );
          }
          source = await reader.read(
            PickedDeviceFile(fileName: fileName, bytes: bytes),
          );
        }

        chunks = chunker.chunk(source.text);
        current = current.copyWith(
          updatedAt: DateTime.now().toUtc(),
          source: source,
          sourceFileName: source.fileName,
          chunks: chunks,
          runningChunkIndices: const {},
          failedChunkIndices: const {},
          clearFailure: true,
          progress: _progressFor(current, chunks.length, active: 0),
        );
        await store.writeSnapshot(current);
      }

      // The snapshot now contains the encrypted extracted source and chunks.
      // Remove the separately encrypted upload bytes as soon as they are no
      // longer needed, including after a crash between the two writes.
      await store.deleteSourceBytes(current.taskId);

      if (cancelToken.isCancelled) {
        return await _cancelOutcome(
          current,
          control: control,
          cancelToken: cancelToken,
        );
      }
      if (chunks.isEmpty) {
        return await _saveFailure(
          current,
          LearningGenerationFailureKind.noExtractableText,
        );
      }

      onPhase?.call(current.phase);
      onProgress(current.progress);
      final apiKey = await apiKeyReader(current.model);
      if (cancelToken.isCancelled) {
        return await _cancelOutcome(
          current,
          control: control,
          cancelToken: cancelToken,
        );
      }

      final outputModes = StructuredOutputModeCache.fromJson({
        for (final entry in current.structuredOutputModes.entries)
          entry.key: entry.value.name,
      });
      final generator = generatorFactory(current.model, apiKey, outputModes);
      if (cancelToken.isCancelled) {
        return await _cancelOutcome(
          current,
          control: control,
          cancelToken: cancelToken,
        );
      }

      final completed = await scheduler.run(
        snapshot: current,
        generator: generator,
        store: store,
        control: control,
        onProgress: onProgress,
        onPhase: onPhase,
        cancelToken: cancelToken,
      );
      current = completed.copyWith(updatedAt: DateTime.now().toUtc());
      await store.writeSnapshot(current);
      return current;
    } on LearningGenerationException catch (error) {
      if (cancelToken.isCancelled ||
          error.kind == LearningGenerationFailureKind.cancelled) {
        return await _cancelOutcome(
          current,
          control: control,
          cancelToken: cancelToken,
        );
      }
      return await _saveFailure(current, error.kind);
    } catch (_) {
      if (cancelToken.isCancelled) {
        return await _cancelOutcome(
          current,
          control: control,
          cancelToken: cancelToken,
        );
      }
      return await _saveFailure(current, LearningGenerationFailureKind.unknown);
    }
  }

  /// Persists a graceful platform interruption as a resumable checkpoint
  /// instead of a user cancellation; only explicit user cancel deletes.
  Future<LearningGenerationTaskSnapshot> _cancelOutcome(
    LearningGenerationTaskSnapshot current, {
    required LearningGenerationTaskControl control,
    required CancelToken cancelToken,
  }) async {
    if (control.interruptRequested && cancelToken.isCancelled) {
      return _saveInterrupted(current);
    }
    return _saveCancellation(current);
  }

  Future<LearningGenerationTaskSnapshot> _saveInterrupted(
    LearningGenerationTaskSnapshot current,
  ) async {
    final pendingRetryWait = current.chunkCheckpoints.any(
      (checkpoint) =>
          checkpoint.failure != null && checkpoint.nextAutoRetryAt != null,
    );
    final progress = current.progress;
    final interrupted = current.copyWith(
      phase: pendingRetryWait
          ? LearningGenerationTaskPhase.retryScheduled
          : LearningGenerationTaskPhase.paused,
      updatedAt: DateTime.now().toUtc(),
      runningChunkIndices: const {},
      clearFailure: !pendingRetryWait,
      progress: LearningGenerationTaskProgress(
        completedChunks: progress.completedChunks,
        totalChunks: progress.totalChunks,
        activeChunks: 0,
        stage: progress.stage,
        currentChunkIndex: progress.currentChunkIndex,
        retryingChunks: pendingRetryWait ? progress.retryingChunks : const {},
        nextAutoRetryAt: pendingRetryWait ? progress.nextAutoRetryAt : null,
      ),
    );
    await store.writeSnapshot(interrupted);
    return interrupted;
  }

  Future<LearningGenerationTaskSnapshot> _saveCancellation(
    LearningGenerationTaskSnapshot current,
  ) async {
    final cancelled = current.copyWith(
      phase: LearningGenerationTaskPhase.cancelled,
      updatedAt: DateTime.now().toUtc(),
      runningChunkIndices: const {},
      failureKind: LearningGenerationFailureKind.cancelled,
      progress: _progressFor(current, current.progress.totalChunks, active: 0),
    );
    await store.writeSnapshot(cancelled);
    return cancelled;
  }

  Future<LearningGenerationTaskSnapshot> _saveFailure(
    LearningGenerationTaskSnapshot current,
    LearningGenerationFailureKind kind,
  ) async {
    final failed = current.copyWith(
      phase: LearningGenerationTaskPhase.failed,
      updatedAt: DateTime.now().toUtc(),
      runningChunkIndices: const {},
      failureKind: kind,
      progress: _progressFor(current, current.progress.totalChunks, active: 0),
    );
    await store.writeSnapshot(failed);
    return failed;
  }

  static LearningGenerationTaskProgress _progressFor(
    LearningGenerationTaskSnapshot snapshot,
    int totalChunks, {
    required int active,
  }) {
    return LearningGenerationTaskProgress(
      completedChunks: snapshot.completedChunks.length,
      totalChunks: totalChunks,
      activeChunks: active,
      stage: snapshot.progress.stage,
    );
  }

  static bool _isSettled(LearningGenerationTaskSnapshot snapshot) {
    return switch (snapshot.phase) {
      LearningGenerationTaskPhase.awaitingMerge ||
      LearningGenerationTaskPhase.merging ||
      LearningGenerationTaskPhase.validating ||
      LearningGenerationTaskPhase.ready ||
      LearningGenerationTaskPhase.cancelled ||
      LearningGenerationTaskPhase.importing ||
      LearningGenerationTaskPhase.imported => true,
      _ => false,
    };
  }
}
