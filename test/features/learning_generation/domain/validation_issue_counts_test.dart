import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/diagnostics/app_diagnostics.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/validation_issue_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/generation_call_counts.dart';
import 'package:first_sentence_mobile/features/learning_generation/application/generation_diagnostics.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

LearningValidationError _error(String message, {String path = r'$.words[0]'}) =>
    LearningValidationError(path: path, message: message);

void main() {
  group('validationIssueCategoryOf', () {
    test('maps fixed decoder messages to redacted labels', () {
      expect(
        validationIssueCategoryOf(_error('The chunk draft is not valid JSON.')),
        ValidationIssueCategory.invalidJson,
      );
      expect(
        validationIssueCategoryOf(
          _error('A fill_blank stem must contain at least three underscores.'),
        ),
        ValidationIssueCategory.questionFormat,
      );
      expect(
        validationIssueCategoryOf(
          _error('A choice question needs 2-6 options.'),
        ),
        ValidationIssueCategory.questionFormat,
      );
      expect(
        validationIssueCategoryOf(
          _error('A choice question must have exactly one answer.'),
        ),
        ValidationIssueCategory.questionFormat,
      );
      expect(
        validationIssueCategoryOf(
          _error(
            'Must contain at least one playable general question without a formKey.',
          ),
        ),
        ValidationIssueCategory.questionCoverage,
      );
      expect(
        validationIssueCategoryOf(_error('Must be a valid language code.')),
        ValidationIssueCategory.language,
      );
      expect(
        validationIssueCategoryOf(_error('Must contain at most 20 words.')),
        ValidationIssueCategory.wordCount,
      );
      expect(
        validationIssueCategoryOf(_error('Brand new decoder wording.')),
        ValidationIssueCategory.other,
      );
    });

    test('never echoes message or path content', () {
      final category = validationIssueCategoryOf(
        _error('Secret source text must remain local', path: r'$.private'),
      );
      expect(category, ValidationIssueCategory.other);
    });
  });

  group('ValidationIssueCounts', () {
    test('accumulates and ranks categories', () {
      final counts = const ValidationIssueCounts().record([
        _error('A choice question needs 2-6 options.'),
        _error('A fill_blank stem must contain at least three underscores.'),
        _error(
          'Must contain at least one playable general question without a formKey.',
        ),
      ]);
      expect(counts.total, 3);
      expect(counts.countFor(ValidationIssueCategory.questionFormat), 2);
      expect(counts.topCategory, ValidationIssueCategory.questionFormat);
      expect(counts.sortedByCount.first.value, 2);
    });

    test('empty record returns the same instance', () {
      final counts = const ValidationIssueCounts();
      expect(identical(counts.record(const []), counts), isTrue);
    });

    test('json round trip preserves only known positive counts', () {
      final counts = const ValidationIssueCounts().record([
        _error('A choice question needs 2-6 options.'),
        _error('The chunk draft is not valid JSON.'),
      ]);
      final decoded = ValidationIssueCounts.fromJson({
        ...counts.toJson(),
        'unknownCategory': 99,
        'keyFormat': 0,
      });
      expect(decoded.total, 2);
      expect(decoded.countFor(ValidationIssueCategory.questionFormat), 1);
      expect(decoded.countFor(ValidationIssueCategory.invalidJson), 1);
      expect(decoded.countFor(ValidationIssueCategory.keyFormat), 0);
    });

    test('legacy snapshots without the field decode to zero', () {
      expect(ValidationIssueCounts.fromJson(const {}).total, 0);
    });

    test('diagnostic map uses only allow-listed flat keys', () {
      final counts = const ValidationIssueCounts().record([
        _error('A choice question needs 2-6 options.'),
        _error('The chunk draft is not valid JSON.'),
      ]);
      final map = counts.toDiagnosticMap();
      for (final key in map.keys) {
        expect(AppDiagnostics.structuredContextKeys, contains(key));
      }
      final sanitized = AppDiagnostics.sanitizeStructuredContext(map);
      expect(sanitized['validationIssueTotal'], 2);
      expect(sanitized['validationIssueTop'], isNotNull);
      expect(
        (map['validationIssueBreakdown'] as String).length,
        lessThanOrEqualTo(40),
      );
    });

    test('breakdown stays within the diagnostics label limit', () {
      final counts = const ValidationIssueCounts().record(
        List.generate(
          9,
          (index) => _error('Brand new decoder wording $index.'),
        ),
      );
      final breakdown =
          counts.toDiagnosticMap()['validationIssueBreakdown'] as String;
      expect(breakdown.length, lessThanOrEqualTo(40));
    });
    test('a full generation diagnostic context survives the entry cap', () {
      final counts = const ValidationIssueCounts().record([
        _error('A choice question needs 2-6 options.'),
        _error('The chunk draft is not valid JSON.'),
      ]);
      final context = <String, Object?>{
        'phase': 'running',
        'chunkIndex': 1,
        'attempt': 1,
        'failureKind': 'schemaInvalid',
        'retryState': 'none',
        'retryDelayMs': 8000,
        'nextRetryInMs': 0,
        'retryingChunkCount': 0,
        'elapsedMs': 1234,
        'reviewChangedCount': 0,
        ...const GenerationCallCounts().toDiagnosticMap(),
        ...counts.toDiagnosticMap(),
      };
      final sanitized = AppDiagnostics.sanitizeStructuredContext(context);
      expect(sanitized.length, context.length);
      expect(sanitized['validationIssueBreakdown'], isNotNull);
      expect(sanitized['manualWordReview'], 0);
    });
    test('GenerationDiagnosticContext emits the issue tally', () {
      final counts = const ValidationIssueCounts().record([
        _error('A choice question needs 2-6 options.'),
        _error('A fill_blank stem must contain at least three underscores.'),
        _error('The chunk draft is not valid JSON.'),
      ]);
      final map = GenerationDiagnosticContext(
        phase: 'running',
        validationIssues: counts,
      ).toMap();
      expect(map['validationIssueTotal'], 3);
      expect(map['validationIssueTop'], 'questionFormat');
      expect(map['validationIssueTopCount'], 2);
      expect(map['validationIssueBreakdown'], isA<String>());
    });
  });
}
