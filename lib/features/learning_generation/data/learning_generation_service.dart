import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../../local_ai/domain/space_id.dart';
import '../../local_learning/domain/canonical_words.dart';
import '../../local_learning/domain/learning_clock.dart';
import '../../local_learning/domain/learning_models.dart';
import '../domain/generated_pack_merger.dart';
import '../domain/generated_pack_models.dart';
import '../domain/chunk_draft_models.dart';
import '../domain/learning_generation_draft.dart';
import '../domain/learning_generation_errors.dart';
import '../domain/learning_material_models.dart';
import '../domain/learning_material_chunker.dart';
import '../domain/reviewed_chunk_draft.dart';
import 'learning_material_generator.dart';
import 'learning_material_reader.dart';
import '../../../core/io/device_file_gateway.dart';

/// User-visible progress for one end-to-end generation run.
class LearningGenerationProgress {
  const LearningGenerationProgress({
    required this.stage,
    required this.completedChunks,
    required this.totalChunks,
    this.currentChunkIndex,
    this.message,
  });

  final LearningGenerationStage stage;

  /// Chunks that finished generating and reviewing so far.
  final int completedChunks;
  final int totalChunks;

  /// Zero-based chunk currently being processed, if any.
  final int? currentChunkIndex;

  /// Optional user-safe detail; never contains raw model output.
  final String? message;
}

/// Runs the full learning-material pipeline: reader → chunker → per-chunk
/// generator → merger.
///
/// A chunk failure after at least one completed chunk returns a partial draft
/// with [LearningGenerationDraft.failedChunkIndex] instead of throwing, so the
/// controller can offer a chunk-level retry without losing completed work.
class LearningGenerationService {
  LearningGenerationService({
    required this.reader,
    required this.chunker,
    required this.generator,
    required this.merger,
    required this.uuid,
    required this.clock,
  });

  final LearningMaterialReader reader;
  final LearningMaterialChunker chunker;
  final LearningMaterialGenerator generator;
  final GeneratedPackMerger merger;
  final Uuid uuid;
  final LearningClock clock;

  /// Generates one pack from [file], reporting [LearningGenerationProgress].
  Future<LearningGenerationDraft> generate({
    required PickedDeviceFile file,
    required SpaceId space,
    required void Function(LearningGenerationProgress) onProgress,
    LearningLanguage? language,
    CancelToken? cancelToken,
  }) async {
    final extracted = await reader.read(file);
    _checkCancelled(cancelToken);

    final chunks = chunker.chunk(extracted.text);
    if (chunks.isEmpty) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.noExtractableText,
      );
    }

    return _generateChunks(
      extracted: extracted,
      chunks: chunks,
      completed: const [],
      initialLanguage: language,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  /// Reruns only the failed chunk of [draft] and re-merges the pack.
  Future<LearningGenerationDraft> retryFailedChunk({
    required LearningGenerationDraft draft,
    required void Function(LearningGenerationProgress) onProgress,
    CancelToken? cancelToken,
  }) async {
    final failedIndex = draft.failedChunkIndex;
    if (failedIndex == null || failedIndex < 0) {
      throw ArgumentError.value(
        draft,
        'draft',
        'Draft has no failed chunk to retry.',
      );
    }
    final chunks = draft.chunks;
    if (failedIndex >= chunks.length) {
      throw ArgumentError.value(
        draft,
        'draft',
        'failedChunkIndex is outside the recorded chunks.',
      );
    }
    _checkCancelled(cancelToken);

    final reviewed = List.of(draft.reviewedChunks);
    final storedLanguage = draft.file.packs.single.language;
    final fixedLanguage = normalizeLanguageCode(storedLanguage.code) == 'und'
        ? (reviewed.isEmpty ? null : reviewed.first.reviewed.language)
        : storedLanguage;
    final generatedHeadwords = <String>[
      for (final chunk in reviewed)
        for (final word in chunk.reviewed.words) word.headword,
    ];

    onProgress(
      LearningGenerationProgress(
        stage: LearningGenerationStage.generating,
        completedChunks: math.min(failedIndex, reviewed.length),
        totalChunks: chunks.length,
        currentChunkIndex: failedIndex,
      ),
    );
    final retried = await generator.generate(
      chunk: chunks[failedIndex],
      fixedLanguage: fixedLanguage,
      generatedHeadwords: generatedHeadwords,
      cancelToken: cancelToken,
      onStage: (stage) => onProgress(
        LearningGenerationProgress(
          stage: stage,
          completedChunks: math.min(failedIndex, reviewed.length),
          totalChunks: chunks.length,
          currentChunkIndex: failedIndex,
        ),
      ),
    );
    reviewed.insert(math.min(failedIndex, reviewed.length), retried);

    return _generateChunks(
      extracted: draft.source,
      chunks: chunks,
      completed: reviewed,
      initialLanguage: fixedLanguage,
      onProgress: onProgress,
      cancelToken: cancelToken,
      packId: draft.file.packs.single.id,
      exportedAt: draft.file.exportedAt ?? clock.nowUtc(),
    );
  }

  Future<LearningGenerationDraft> _generateChunks({
    required ExtractedLearningMaterial extracted,
    required List<LearningMaterialChunk> chunks,
    required List<ReviewedChunkDraft> completed,
    required void Function(LearningGenerationProgress) onProgress,
    required CancelToken? cancelToken,
    LearningLanguage? initialLanguage,
    String? packId,
    DateTime? exportedAt,
  }) async {
    final reviewed = List.of(completed);
    final resolvedPackId = packId ?? 'generated.${uuid.v4()}';
    final resolvedExportedAt = exportedAt ?? clock.nowUtc();
    var fixedLanguage =
        initialLanguage ??
        (reviewed.isEmpty ? null : reviewed.first.reviewed.language);
    final generatedHeadwords = <String>[
      for (final chunk in reviewed)
        for (final word in chunk.reviewed.words) word.headword,
    ];

    for (var index = reviewed.length; index < chunks.length; index++) {
      _checkCancelled(cancelToken);
      _emitChunkProgress(
        onProgress,
        stage: LearningGenerationStage.generating,
        completed: reviewed.length,
        total: chunks.length,
        current: index,
      );
      try {
        final result = await generator.generate(
          chunk: chunks[index],
          fixedLanguage: fixedLanguage,
          generatedHeadwords: List.of(generatedHeadwords),
          cancelToken: cancelToken,
          onStage: (stage) => _emitChunkProgress(
            onProgress,
            stage: stage,
            completed: reviewed.length,
            total: chunks.length,
            current: index,
          ),
        );
        fixedLanguage ??= result.reviewed.language;
        generatedHeadwords.addAll(
          result.reviewed.words.map((word) => word.headword),
        );
        reviewed.add(result);
      } on LearningGenerationException catch (error) {
        if (error.kind == LearningGenerationFailureKind.cancelled ||
            cancelToken?.isCancelled == true) {
          rethrow;
        }
        return _merge(
          source: extracted,
          chunks: chunks,
          reviewed: reviewed,
          packId: resolvedPackId,
          exportedAt: resolvedExportedAt,
          onProgress: onProgress,
          failedChunkIndex: index,
          failureKind: error.kind,
          language: fixedLanguage,
        );
      }
    }

    return _merge(
      source: extracted,
      chunks: chunks,
      reviewed: reviewed,
      packId: resolvedPackId,
      exportedAt: resolvedExportedAt,
      onProgress: onProgress,
      language: fixedLanguage,
    );
  }

  Future<LearningGenerationDraft> _merge({
    required ExtractedLearningMaterial source,
    required List<LearningMaterialChunk> chunks,
    required List<ReviewedChunkDraft> reviewed,
    required String packId,
    required DateTime exportedAt,
    required void Function(LearningGenerationProgress) onProgress,
    int? failedChunkIndex,
    LearningGenerationFailureKind? failureKind,
    LearningLanguage? language,
  }) async {
    onProgress(
      LearningGenerationProgress(
        stage: LearningGenerationStage.merging,
        completedChunks: reviewed.length,
        totalChunks: chunks.length,
      ),
    );
    final GeneratedPackMergeResult result;
    try {
      result = await merger.merge(
        source: source,
        chunks: reviewed,
        packId: packId,
        exportedAt: exportedAt,
        language: language,
      );
    } on LearningGenerationException {
      if (failedChunkIndex != null) {
        return _retryableDraft(
          source: source,
          chunks: chunks,
          reviewed: reviewed,
          packId: packId,
          exportedAt: exportedAt,
          failedChunkIndex: failedChunkIndex,
          failureKind: failureKind ?? LearningGenerationFailureKind.unknown,
          language: language,
        );
      }
      rethrow;
    }

    onProgress(
      LearningGenerationProgress(
        stage: LearningGenerationStage.validating,
        completedChunks: reviewed.length,
        totalChunks: chunks.length,
      ),
    );

    return LearningGenerationDraft(
      source: source,
      chunks: chunks,
      reviewedChunks: reviewed,
      file: result.file,
      notices: result.notices,
      wordChunkIndex: result.wordChunkIndex,
      reviewChangedCount: _reviewChangedCount(reviewed),
      failedChunkIndex: failedChunkIndex,
      failureKind: failureKind,
    );
  }

  LearningGenerationDraft _retryableDraft({
    required ExtractedLearningMaterial source,
    required List<LearningMaterialChunk> chunks,
    required List<ReviewedChunkDraft> reviewed,
    required String packId,
    required DateTime exportedAt,
    required int failedChunkIndex,
    required LearningGenerationFailureKind failureKind,
    LearningLanguage? language,
  }) {
    return LearningGenerationDraft(
      source: source,
      chunks: chunks,
      reviewedChunks: reviewed,
      file: LearningContentFile(
        exportedAt: exportedAt,
        packs: [
          LearningPack(
            id: packId,
            version: 1,
            title: source.fileName,
            language:
                language ?? const LearningLanguage(code: 'und', name: '待生成'),
            words: const [],
          ),
        ],
      ),
      notices: const [],
      wordChunkIndex: const {},
      reviewChangedCount: _reviewChangedCount(reviewed),
      failedChunkIndex: failedChunkIndex,
      failureKind: failureKind,
    );
  }

  void _emitChunkProgress(
    void Function(LearningGenerationProgress) onProgress, {
    required LearningGenerationStage stage,
    required int completed,
    required int total,
    required int current,
  }) {
    onProgress(
      LearningGenerationProgress(
        stage: stage,
        completedChunks: completed,
        totalChunks: total,
        currentChunkIndex: current,
      ),
    );
  }

  /// Counts words whose canonical JSON changed between initial draft and
  /// automatic review. Display-only; never shown as a quality guarantee.
  static int _reviewChangedCount(List<ReviewedChunkDraft> chunks) {
    var changed = 0;
    for (final chunk in chunks) {
      final initial = chunk.initial.words;
      final reviewedWords = chunk.reviewed.words;
      changed += (initial.length - reviewedWords.length).abs();
      final shared = math.min(initial.length, reviewedWords.length);
      for (var index = 0; index < shared; index++) {
        if (jsonEncode(_canonicalWord(initial[index])) !=
            jsonEncode(_canonicalWord(reviewedWords[index]))) {
          changed++;
        }
      }
    }
    return changed;
  }

  static Map<String, Object?> _canonicalWord(ChunkWordDraft word) {
    return <String, Object?>{
      'headword': word.headword,
      'reading': word.reading,
      'partOfSpeech': word.partOfSpeech,
      'definitions': word.definitions,
      'examples': word.examples
          .map(
            (example) => <String, Object?>{
              'text': example.text,
              'translation': example.translation,
            },
          )
          .toList(growable: false),
      'senseKey': word.senseKey,
      'forms': word.forms
          .map(
            (form) => <String, Object?>{
              'key': form.key,
              'text': form.text,
              'label': form.label,
            },
          )
          .toList(growable: false),
      'questions': word.questions
          .map(
            (question) => <String, Object?>{
              'type': question.type.jsonValue,
              'stem': question.stem,
              'options': question.options,
              'answers': question.answers,
              'explanation': question.explanation,
              'caseSensitive': question.caseSensitive,
              'formKey': question.formKey,
            },
          )
          .toList(growable: false),
    };
  }

  static void _checkCancelled(CancelToken? cancelToken) {
    if (cancelToken?.isCancelled ?? false) {
      throw LearningGenerationException(
        LearningGenerationFailureKind.cancelled,
      );
    }
  }
}
