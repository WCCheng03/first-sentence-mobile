import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';

void main() {
  group('GenerationCallCounts', () {
    test('starts at zero and increments without mutating the source', () {
      const empty = GenerationCallCounts();

      final generation = empty.increment(GenerationCallCategory.generation);
      final review = generation.increment(GenerationCallCategory.review);

      expect(empty.countFor(GenerationCallCategory.generation), 0);
      expect(empty.total, 0);
      expect(generation.countFor(GenerationCallCategory.generation), 1);
      expect(generation.total, 1);
      expect(review.countFor(GenerationCallCategory.generation), 1);
      expect(review.countFor(GenerationCallCategory.review), 1);
      expect(review.total, 2);
    });

    test(
      'keeps compatibility fallback and network retry as separate counts',
      () {
        final counts = const GenerationCallCounts()
            .increment(GenerationCallCategory.compatibilityFallback)
            .increment(GenerationCallCategory.compatibilityFallback)
            .increment(GenerationCallCategory.networkRetry)
            .increment(GenerationCallCategory.manualWordReview);

        expect(
          counts.countFor(GenerationCallCategory.compatibilityFallback),
          2,
        );
        expect(counts.countFor(GenerationCallCategory.networkRetry), 1);
        expect(counts.countFor(GenerationCallCategory.manualWordReview), 1);
        expect(counts.total, 4);
      },
    );

    test(
      'component counters distinguish first call, repair and fresh retry',
      () {
        final counts = const GenerationCallCounts()
            .increment(GenerationCallCategory.wordCore)
            .increment(GenerationCallCategory.wordCoreRepair)
            .increment(GenerationCallCategory.wordCoreFreshRetry);

        expect(counts.countFor(GenerationCallCategory.wordCore), 1);
        expect(counts.countFor(GenerationCallCategory.wordCoreRepair), 1);
        expect(counts.countFor(GenerationCallCategory.wordCoreFreshRetry), 1);
      },
    );

    test(
      'component counters use safe diagnostic keys and tolerate legacy JSON',
      () {
        var counts = const GenerationCallCounts();
        final components = [
          GenerationCallCategory.wordCore,
          GenerationCallCategory.wordCoreRepair,
          GenerationCallCategory.wordCoreFreshRetry,
          GenerationCallCategory.wordQuestions,
          GenerationCallCategory.wordQuestionsRepair,
          GenerationCallCategory.wordQuestionsFreshRetry,
          GenerationCallCategory.wordReview,
          GenerationCallCategory.wordReviewCorrection,
        ];
        for (final category in components) {
          counts = counts.increment(category);
        }

        final diagnostics = counts.toDiagnosticMap();
        expect(diagnostics, containsPair('wordCoreCalls', 1));
        expect(diagnostics, containsPair('wordCoreRepairCalls', 1));
        expect(diagnostics, containsPair('wordCoreFreshRetryCalls', 1));
        expect(diagnostics, containsPair('wordQuestionsCalls', 1));
        expect(diagnostics, containsPair('wordQuestionsRepairCalls', 1));
        expect(diagnostics, containsPair('wordQuestionsFreshRetryCalls', 1));
        expect(diagnostics, containsPair('wordReviewCalls', 1));
        expect(diagnostics, containsPair('wordReviewCorrectionCalls', 1));
        expect(diagnostics.values, everyElement(isA<int>()));

        final legacy = GenerationCallCounts.fromJson(const {
          'generation': 2,
          'compatibilityFallback': 1,
        });
        for (final category in components) {
          expect(legacy.countFor(category), 0, reason: category.name);
        }
        expect(legacy.countFor(GenerationCallCategory.generation), 2);
        expect(legacy.total, 3);
      },
    );

    test(
      'extraction and word generation categories map to diagnostic keys',
      () {
        var counts = const GenerationCallCounts();
        for (final category in [
          GenerationCallCategory.extraction,
          GenerationCallCategory.extractionRepair,
          GenerationCallCategory.wordGeneration,
          GenerationCallCategory.wordGenerationRepair,
        ]) {
          counts = counts.increment(category);
        }

        final diagnostics = counts.toDiagnosticMap();
        expect(diagnostics['extractionCalls'], 1);
        expect(diagnostics['extractionRepairCalls'], 1);
        expect(diagnostics['wordGenerationCalls'], 1);
        expect(diagnostics['wordGenerationRepairCalls'], 1);

        final decoded = GenerationCallCounts.fromJson(counts.toJson());
        expect(decoded.countFor(GenerationCallCategory.extraction), 1);
        expect(decoded.countFor(GenerationCallCategory.extractionRepair), 1);
        expect(decoded.countFor(GenerationCallCategory.wordGeneration), 1);
        expect(
          decoded.countFor(GenerationCallCategory.wordGenerationRepair),
          1,
        );
        expect(decoded.total, 4);
      },
    );

    test('JSON round-trip preserves every call category', () {
      var counts = const GenerationCallCounts();
      for (final category in GenerationCallCategory.values) {
        counts = counts.increment(category);
      }

      final json = counts.toJson();
      final decoded = GenerationCallCounts.fromJson(json);

      expect(
        json.keys,
        containsAll(GenerationCallCategory.values.map((value) => value.name)),
      );
      for (final category in GenerationCallCategory.values) {
        expect(decoded.countFor(category), 1, reason: category.name);
      }
      expect(decoded.total, GenerationCallCategory.values.length);
    });
  });
}
