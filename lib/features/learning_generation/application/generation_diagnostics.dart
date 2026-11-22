import '../domain/generation_call_counts.dart';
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

  Map<String, Object?> toMap() {
    return <String, Object?>{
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
  }
}
