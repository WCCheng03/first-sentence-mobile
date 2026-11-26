import '../../local_ai/domain/structured_llm_models.dart';
import '../domain/generation_call_counts.dart';
import '../domain/generation_gap_models.dart';
import '../domain/validation_issue_counts.dart';

/// Privacy-safe context for generation diagnostics.
///
/// Every field is a counter, index or fixed enum label. Source text, file
/// names, prompts, responses, keys, headers and endpoints have no place in
/// this object, and [toMap] only emits keys that `AppDiagnostics` allow-lists.
class GenerationDiagnosticContext {
  const GenerationDiagnosticContext({
    this.phase,
    this.chunkIndex,
    this.attempt,
    this.failureKind,
    this.retryState,
    this.retryDelayMs,
    this.nextRetryInMs,
    this.retryingChunkCount,
    this.callCounts,
    this.validationIssues,
    this.elapsedMs,
    this.reviewChangedCount,
    this.structuredOutputMode,
    this.structuredOutputFallbackFrom,
    this.structuredOutputFallbackTo,
    this.outputTruncated,
    this.wordCompletedCount,
    this.wordSkippedCount,
    this.skipReasonTop,
    this.reviewUnavailableCount,
    this.repairRecoveredCount,
    this.freshRetryRecoveredCount,
  });

  final String? phase;
  final int? chunkIndex;
  final int? attempt;
  final String? failureKind;
  final String? retryState;
  final int? retryDelayMs;
  final int? nextRetryInMs;
  final int? retryingChunkCount;
  final GenerationCallCounts? callCounts;
  final ValidationIssueCounts? validationIssues;
  final int? elapsedMs;
  final int? reviewChangedCount;

  /// Task-level summaries, not per-event mode measurements. The controller
  /// derives them deterministically from the snapshot's successful-mode map
  /// and the model's native protocol mode.
  final String? structuredOutputMode;
  final String? structuredOutputFallbackFrom;
  final String? structuredOutputFallbackTo;

  /// Real, persisted task counters: [outputTruncated] comes from provider
  /// `length` finish reasons, and the recovery counts from accepted repairs or
  /// fresh regenerations only.
  final bool? outputTruncated;
  final int? wordCompletedCount;
  final int? wordSkippedCount;
  final String? skipReasonTop;
  final int? reviewUnavailableCount;
  final int? repairRecoveredCount;
  final int? freshRetryRecoveredCount;

  Map<String, Object?> toMap() {
    final result = <String, Object?>{
      if (phase != null) 'phase': phase,
      if (chunkIndex != null) 'chunkIndex': chunkIndex,
      if (attempt != null) 'attempt': attempt,
      if (failureKind != null) 'failureKind': failureKind,
      if (retryState != null) 'retryState': retryState,
      if (retryDelayMs != null) 'retryDelayMs': retryDelayMs,
      if (nextRetryInMs != null) 'nextRetryInMs': nextRetryInMs,
      if (retryingChunkCount != null) 'retryingChunkCount': retryingChunkCount,
      if (elapsedMs != null) 'elapsedMs': elapsedMs,
      if (reviewChangedCount != null) 'reviewChangedCount': reviewChangedCount,
      if (callCounts != null) ...callCounts!.toDiagnosticMap(),
      if (validationIssues != null) ...validationIssues!.toDiagnosticMap(),
    };
    final mode = _fixedModeName(structuredOutputMode);
    if (mode != null) {
      result['structuredOutputMode'] = mode;
    }
    final fallbackFrom = _fixedModeName(structuredOutputFallbackFrom);
    if (fallbackFrom != null) {
      result['structuredOutputFallbackFrom'] = fallbackFrom;
    }
    final fallbackTo = _fixedModeName(structuredOutputFallbackTo);
    if (fallbackTo != null) {
      result['structuredOutputFallbackTo'] = fallbackTo;
    }
    if (outputTruncated != null) {
      result['outputTruncated'] = outputTruncated!;
    }
    if (wordCompletedCount != null) {
      result['wordCompletedCount'] = wordCompletedCount!;
    }
    if (wordSkippedCount != null) {
      result['wordSkippedCount'] = wordSkippedCount!;
    }
    final skipReason = _fixedSkipReason(skipReasonTop);
    if (skipReason != null) {
      result['skipReasonTop'] = skipReason;
    }
    if (reviewUnavailableCount != null) {
      result['reviewUnavailableCount'] = reviewUnavailableCount!;
    }
    if (repairRecoveredCount != null) {
      result['repairRecoveredCount'] = repairRecoveredCount!;
    }
    if (freshRetryRecoveredCount != null) {
      result['freshRetryRecoveredCount'] = freshRetryRecoveredCount!;
    }
    return result;
  }

  /// Only fixed mode names may reach diagnostics. A malformed label is
  /// dropped instead of being sanitized into an unpredictable value.
  static String? _fixedModeName(String? value) {
    if (value == null) {
      return null;
    }
    for (final mode in StructuredOutputMode.values) {
      if (mode.name == value) {
        return value;
      }
    }
    return null;
  }

  /// Skip reasons are fixed enum labels or the fixed chunk-gap sentinel.
  static String? _fixedSkipReason(String? value) {
    if (value == null) {
      return null;
    }
    if (value == defaultSkippedChunkReason) {
      return value;
    }
    for (final reason in WordSkipReason.values) {
      if (reason.name == value) {
        return value;
      }
    }
    return null;
  }
}
