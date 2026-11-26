/// Model request categories reported to the user.
enum GenerationCallCategory {
  generation,
  generationRepair,
  extraction,
  extractionRepair,
  wordGeneration,
  wordGenerationRepair,
  review,
  reviewRepair,
  compatibilityFallback,
  networkRetry,
  manualWordReview,
  wordCore,
  wordCoreRepair,
  wordCoreFreshRetry,
  wordQuestions,
  wordQuestionsRepair,
  wordQuestionsFreshRetry,
  wordReview,
  wordReviewCorrection,
}

/// Immutable per-category model request counter.
class GenerationCallCounts {
  const GenerationCallCounts() : _counts = const {};

  GenerationCallCounts._(this._counts);

  final Map<GenerationCallCategory, int> _counts;

  int countFor(GenerationCallCategory category) => _counts[category] ?? 0;

  int get total => _counts.values.fold<int>(0, (sum, count) => sum + count);

  GenerationCallCounts increment(GenerationCallCategory category) {
    final next = <GenerationCallCategory, int>{
      ..._counts,
      category: countFor(category) + 1,
    };
    return GenerationCallCounts._(Map.unmodifiable(next));
  }

  Map<String, Object?> toJson() => <String, Object?>{
    for (final category in GenerationCallCategory.values)
      category.name: countFor(category),
  };

  /// Safe counter names for the redacted diagnostics bundle.
  Map<String, int> toDiagnosticMap() => <String, int>{
    'generationCalls': countFor(GenerationCallCategory.generation),
    'generationRepairCalls': countFor(GenerationCallCategory.generationRepair),
    'extractionCalls': countFor(GenerationCallCategory.extraction),
    'extractionRepairCalls': countFor(GenerationCallCategory.extractionRepair),
    'wordGenerationCalls': countFor(GenerationCallCategory.wordGeneration),
    'wordGenerationRepairCalls': countFor(
      GenerationCallCategory.wordGenerationRepair,
    ),
    'reviewCalls': countFor(GenerationCallCategory.review),
    'reviewRepairCalls': countFor(GenerationCallCategory.reviewRepair),
    'compatibilityFallback': countFor(
      GenerationCallCategory.compatibilityFallback,
    ),
    'networkRetry': countFor(GenerationCallCategory.networkRetry),
    'manualWordReview': countFor(GenerationCallCategory.manualWordReview),
    'wordCoreCalls': countFor(GenerationCallCategory.wordCore),
    'wordCoreRepairCalls': countFor(GenerationCallCategory.wordCoreRepair),
    'wordCoreFreshRetryCalls': countFor(
      GenerationCallCategory.wordCoreFreshRetry,
    ),
    'wordQuestionsCalls': countFor(GenerationCallCategory.wordQuestions),
    'wordQuestionsRepairCalls': countFor(
      GenerationCallCategory.wordQuestionsRepair,
    ),
    'wordQuestionsFreshRetryCalls': countFor(
      GenerationCallCategory.wordQuestionsFreshRetry,
    ),
    'wordReviewCalls': countFor(GenerationCallCategory.wordReview),
    'wordReviewCorrectionCalls': countFor(
      GenerationCallCategory.wordReviewCorrection,
    ),
  };

  factory GenerationCallCounts.fromJson(Map<String, Object?> json) {
    final counts = <GenerationCallCategory, int>{};
    for (final category in GenerationCallCategory.values) {
      final value = json[category.name];
      if (value is int && value != 0) {
        counts[category] = value;
      }
    }
    return GenerationCallCounts._(Map.unmodifiable(counts));
  }
}
