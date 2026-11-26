import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_schemas.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_generation_contracts.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_review_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

void main() {
  group('wordReviewJsonSchema', () {
    test('schema is strict at every object level', () {
      _expectOpenAiStrict(wordReviewJsonSchema());
    });

    test('schema rejects a full revised word field', () {
      final review = validReviewJson();
      review['word'] = {'headword': 'commute'};

      expect(_validator().validate(review).isValid, isFalse);
    });
  });

  group('WordReviewDecoder', () {
    test('review result rejects an unknown finding code', () {
      expect(
        () => const WordReviewDecoder().decode({
          'verdict': 'fixable',
          'findings': [
            {'code': 'invented_code', 'formKey': null, 'questionIndex': null},
          ],
        }),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder maps an ok review with no findings', () {
      final review = const WordReviewDecoder().decode(validReviewJson());

      expect(review.verdict, WordReviewVerdict.ok);
      expect(review.findings, isEmpty);
    });

    test(
      'decoder maps a fixable finding with form and question references',
      () {
        final review = const WordReviewDecoder().decode(<String, Object?>{
          'verdict': 'fixable',
          'findings': [
            {
              'code': 'answerMismatch',
              'formKey': 'third_person',
              'questionIndex': 2,
            },
          ],
        });

        expect(review.verdict, WordReviewVerdict.fixable);
        expect(
          review.findings.single.code,
          WordReviewFindingCode.answerMismatch,
        );
        expect(review.findings.single.formKey, 'third_person');
        expect(review.findings.single.questionIndex, 2);
      },
    );

    test('decoder rejects a full revised word without echoing its content', () {
      final review = validReviewJson();
      review['word'] = {'headword': 'TOP SECRET REVISED WORD'};

      try {
        const WordReviewDecoder().decode(review);
        fail('Expected the revised word field to be rejected.');
      } on LearningFormatException catch (error) {
        final diagnostics = error.errors
            .map((issue) => '${issue.path}: ${issue.message}')
            .join('\n');
        expect(diagnostics, isNot(contains('TOP SECRET')));
      }
    });

    test('decoder rejects more than twenty findings', () {
      final findings = List<Map<String, Object?>>.generate(21, (_) {
        return <String, Object?>{
          'code': 'other',
          'formKey': null,
          'questionIndex': null,
        };
      });

      expect(
        () => const WordReviewDecoder().decode(<String, Object?>{
          'verdict': 'ok',
          'findings': findings,
        }),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('decoder rejects an unsupported verdict', () {
      try {
        const WordReviewDecoder().decode(<String, Object?>{
          'verdict': 'unknown_verdict',
          'findings': <Object?>[],
        });
        fail('Expected the unsupported verdict to be rejected.');
      } on LearningFormatException catch (error) {
        expect(error.errors.single.path, 'verdict');
      }
    });

    test('decoder rejects a negative question index', () {
      try {
        const WordReviewDecoder().decode(<String, Object?>{
          'verdict': 'fixable',
          'findings': [
            {'code': 'questionCoverage', 'formKey': null, 'questionIndex': -1},
          ],
        });
        fail('Expected the negative question index to be rejected.');
      } on LearningFormatException catch (error) {
        expect(error.errors.single.path, 'findings[0].questionIndex');
      }
    });

    test('decoder rejects an invalid finding form key', () {
      try {
        const WordReviewDecoder().decode(<String, Object?>{
          'verdict': 'fixable',
          'findings': [
            {'code': 'formMismatch', 'formKey': 'Base', 'questionIndex': null},
          ],
        });
        fail('Expected the invalid form key to be rejected.');
      } on LearningFormatException catch (error) {
        expect(error.errors.single.path, 'findings[0].formKey');
      }
    });

    test('decoder accepts a JSON string inside one Markdown fence', () {
      final source = '```json\n${jsonEncode(validReviewJson())}\n```';

      final review = const WordReviewDecoder().decode(source);

      expect(review.verdict, WordReviewVerdict.ok);
    });

    test('decoder rejects a non-object JSON root', () {
      expect(
        () => const WordReviewDecoder().decode('[]'),
        throwsA(isA<LearningFormatException>()),
      );
    });
  });
}

Map<String, Object?> validReviewJson() => <String, Object?>{
  'verdict': 'ok',
  'findings': <Object?>[],
};

JsonSchema _validator() => JsonSchema.create(wordReviewJsonSchema());

void _expectOpenAiStrict(Object? node) {
  if (node is Map) {
    if (node['type'] == 'object') {
      final properties =
          (node['properties'] as Map?)?.keys.cast<String>().toSet() ?? {};
      final required =
          (node['required'] as List?)?.cast<String>().toSet() ?? {};
      expect(required, properties);
      expect(node['additionalProperties'], isFalse);
    }
    for (final keyword in const [
      'pattern',
      'minItems',
      'maxItems',
      'uniqueItems',
      'allOf',
      'if',
      'then',
      'not',
      r'$schema',
      r'$id',
    ]) {
      expect(node.containsKey(keyword), isFalse);
    }
    for (final value in node.values) {
      _expectOpenAiStrict(value);
    }
  } else if (node is List) {
    for (final value in node) {
      _expectOpenAiStrict(value);
    }
  }
}
