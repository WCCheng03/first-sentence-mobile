import '../data/learning_material_generator.dart';
import 'generation_call_counts.dart';
import 'learning_generation_errors.dart';
import '../../local_learning/domain/learning_errors.dart';

/// Broad recovery category for a user-safe generation failure.
enum GenerationFailureCategory {
  configuration,
  networkBeforeSend,
  networkUncertain,
  rateLimited,
  server,
  output,
  import,
  storage,
  cancelled,
  unknown,
}

/// Single next action the UI should offer for a generation failure.
enum GenerationFailureAction {
  retryNow,
  waitAndRetry,
  changeModel,
  openSettings,
  chooseAnotherFile,
  viewIssues,
  none,
}

/// Typed, privacy-safe failure with a stage, recommended action and retry
/// certainty.
class GenerationFailure {
  GenerationFailure({
    required this.kind,
    required this.category,
    required this.action,
    required this.stage,
    this.chunkIndex,
    this.requestDefinitelyNotSent = false,
    this.callCategory,
    List<LearningValidationError> issues = const [],
  }) : issues = normalizeLearningGenerationIssues(issues);

  final LearningGenerationFailureKind kind;
  final GenerationFailureCategory category;
  final GenerationFailureAction action;
  final LearningGenerationStage stage;
  final int? chunkIndex;

  /// True only for a connection failure proven to have happened before send.
  final bool requestDefinitelyNotSent;

  /// Generator call that failed, used to charge the matching component retry
  /// budget. Null for legacy snapshots and non-generator failures.
  final GenerationCallCategory? callCategory;

  /// Bounded local validation details. Empty when no detail was captured.
  final List<LearningValidationError> issues;

  bool get isAutoRetryEligible =>
      category == GenerationFailureCategory.networkBeforeSend &&
      requestDefinitelyNotSent;

  String get safeMessage =>
      category == GenerationFailureCategory.networkUncertain
      ? '网络结果不确定，模型服务可能已收到请求；再次重试可能产生额外费用'
      : learningGenerationSafeMessage(kind);

  factory GenerationFailure.fromKind(
    LearningGenerationFailureKind kind, {
    required LearningGenerationStage stage,
    int? chunkIndex,
    bool requestDefinitelyNotSent = false,
    GenerationCallCategory? callCategory,
    List<LearningValidationError> issues = const [],
  }) {
    final classification = switch (kind) {
      LearningGenerationFailureKind.unsupportedFile ||
      LearningGenerationFailureKind.fileTooLarge ||
      LearningGenerationFailureKind.encryptedPdf ||
      LearningGenerationFailureKind.corruptPdf ||
      LearningGenerationFailureKind.noExtractableText ||
      LearningGenerationFailureKind.unsupportedEncoding ||
      LearningGenerationFailureKind.textTooLong => (
        category: GenerationFailureCategory.import,
        action: GenerationFailureAction.chooseAnotherFile,
      ),
      LearningGenerationFailureKind.noModel => (
        category: GenerationFailureCategory.configuration,
        action: GenerationFailureAction.openSettings,
      ),
      LearningGenerationFailureKind.unauthorized ||
      LearningGenerationFailureKind.modelNotFound => (
        category: GenerationFailureCategory.configuration,
        action: GenerationFailureAction.changeModel,
      ),
      LearningGenerationFailureKind.network =>
        requestDefinitelyNotSent
            ? (
                category: GenerationFailureCategory.networkBeforeSend,
                action: GenerationFailureAction.retryNow,
              )
            : (
                category: GenerationFailureCategory.networkUncertain,
                action: GenerationFailureAction.retryNow,
              ),
      LearningGenerationFailureKind.rateLimited => (
        category: GenerationFailureCategory.rateLimited,
        action: GenerationFailureAction.waitAndRetry,
      ),
      LearningGenerationFailureKind.server => (
        category: GenerationFailureCategory.server,
        action: GenerationFailureAction.waitAndRetry,
      ),
      LearningGenerationFailureKind.invalidJson ||
      LearningGenerationFailureKind.schemaInvalid ||
      LearningGenerationFailureKind.languageConflict => (
        category: GenerationFailureCategory.output,
        action: GenerationFailureAction.viewIssues,
      ),
      LearningGenerationFailureKind.importFailed => (
        category: GenerationFailureCategory.import,
        action: GenerationFailureAction.retryNow,
      ),
      LearningGenerationFailureKind.insufficientGeneratedWords => (
        category: GenerationFailureCategory.output,
        action: GenerationFailureAction.retryNow,
      ),
      LearningGenerationFailureKind.cancelled => (
        category: GenerationFailureCategory.cancelled,
        action: GenerationFailureAction.none,
      ),
      LearningGenerationFailureKind.taskStartFailed => (
        category: GenerationFailureCategory.unknown,
        action: GenerationFailureAction.retryNow,
      ),
      LearningGenerationFailureKind.unknown => (
        category: GenerationFailureCategory.unknown,
        action: GenerationFailureAction.retryNow,
      ),
    };

    return GenerationFailure(
      kind: kind,
      category: classification.category,
      action: classification.action,
      stage: stage,
      chunkIndex: chunkIndex,
      requestDefinitelyNotSent:
          kind == LearningGenerationFailureKind.network &&
          requestDefinitelyNotSent,
      callCategory: callCategory,
      issues: issues,
    );
  }
}
