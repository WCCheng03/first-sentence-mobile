import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/question_batch_decoder.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_schemas.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_models.dart';

void main() {
  group('wordQuestionsJsonSchema', () {
    test('schema is strict at every object level', () {
      _expectOpenAiStrict(wordQuestionsJsonSchema());
    });

    test('schema accepts explicit nulls for optional question fields', () {
      final validator = _schemaValidator();

      expect(
        validator.validate(<String, Object?>{
          'questions': [_choiceQuestion()],
        }).isValid,
        isTrue,
      );
    });
  });

  group('QuestionBatchDecoder', () {
    test('question batch keeps valid questions and reports invalid ones', () {
      const decoder = QuestionBatchDecoder();
      final result = decoder.decode(
        {
          'questions': [
            _choiceQuestion()..['formKey'] = 'base',
            {
              'type': 'fill_blank',
              'stem': 'I ___ daily.',
              'options': null,
              'answers': ['commute'],
              'explanation': null,
              'caseSensitive': null,
              'formKey': 'missing',
            },
          ],
        },
        allowedFormKeys: {'base'},
      );

      expect(result.questions, hasLength(1));
      expect(result.questions.single.formKey, 'base');
      expect(result.rejected.single.path, 'questions[1].formKey');
    });

    test('root without a questions array throws', () {
      expect(
        () => const QuestionBatchDecoder().decode(
          <String, Object?>{},
          allowedFormKeys: const {'base'},
        ),
        throwsA(isA<LearningFormatException>()),
      );
      expect(
        () => const QuestionBatchDecoder().decode(
          <String, Object?>{'questions': 'not an array'},
          allowedFormKeys: const {'base'},
        ),
        throwsA(isA<LearningFormatException>()),
      );
    });

    test('root unknown field throws without echoing its content', () {
      try {
        const QuestionBatchDecoder().decode(
          <String, Object?>{
            'questions': <Object?>[],
            'TOP SECRET FIELD': 'TOP SECRET VALUE',
          },
          allowedFormKeys: const {'base'},
        );
        fail('Expected the unknown root field to be rejected.');
      } on LearningFormatException catch (error) {
        final diagnostics = error.errors
            .map((issue) => '${issue.path}: ${issue.message}')
            .join('\n');
        expect(diagnostics, isNot(contains('TOP SECRET')));
      }
    });

    test('unsupported type is rejected only for that question', () {
      final result = const QuestionBatchDecoder().decode(
        <String, Object?>{
          'questions': [
            {..._choiceQuestion(), 'type': 'open_text'},
            _choiceQuestion(),
          ],
        },
        allowedFormKeys: const {'base'},
      );

      expect(result.questions, hasLength(1));
      expect(
        result.rejected.map((issue) => issue.path),
        contains('questions[0].type'),
      );
    });

    test(
      'choice answer outside options is rejected only for that question',
      () {
        final result = const QuestionBatchDecoder().decode(
          <String, Object?>{
            'questions': [
              {
                ..._choiceQuestion(),
                'answers': ['missing'],
              },
              _choiceQuestion(),
            ],
          },
          allowedFormKeys: const {'base'},
        );

        expect(result.questions, hasLength(1));
        expect(result.rejected.single.path, 'questions[0].answers');
      },
    );

    test('fill blank stem without underscores is rejected per item', () {
      final result = const QuestionBatchDecoder().decode(
        <String, Object?>{
          'questions': [
            {
              'type': 'fill_blank',
              'stem': 'I commute by train.',
              'options': null,
              'answers': ['commute'],
              'explanation': null,
              'caseSensitive': null,
              'formKey': null,
            },
          ],
        },
        allowedFormKeys: const {'base'},
      );

      expect(result.questions, isEmpty);
      expect(result.rejected.single.path, 'questions[0].stem');
    });

    test('case sensitivity on a choice question is rejected per item', () {
      final result = const QuestionBatchDecoder().decode(
        <String, Object?>{
          'questions': [
            {..._choiceQuestion(), 'caseSensitive': false},
          ],
        },
        allowedFormKeys: const {'base'},
      );

      expect(result.questions, isEmpty);
      expect(result.rejected.single.path, 'questions[0].caseSensitive');
    });

    test('item unknown field is reported per item without echoing content', () {
      final result = const QuestionBatchDecoder().decode(
        <String, Object?>{
          'questions': [
            {..._choiceQuestion(), 'TOP SECRET FIELD': 'TOP SECRET VALUE'},
          ],
        },
        allowedFormKeys: const {'base'},
      );

      expect(result.questions, isEmpty);
      final diagnostics = result.rejected
          .map((issue) => '${issue.path}: ${issue.message}')
          .join('\n');
      expect(result.rejected.single.path, 'questions[0]');
      expect(diagnostics, isNot(contains('TOP SECRET')));
    });

    test('decoder normalizes valid question text and arrays', () {
      final result = const QuestionBatchDecoder().decode(
        <String, Object?>{
          'questions': [
            {
              ..._choiceQuestion(),
              'stem': '  Which  form means travel?  ',
              'options': ['commute', 'arrive'],
              'answers': ['commute'],
            },
          ],
        },
        allowedFormKeys: const {'base'},
      );

      expect(result.questions.single.stem, 'Which form means travel?');
      expect(result.questions.single.type, LearningQuestionType.choice);
      expect(result.rejected, isEmpty);
    });
  });
}

Map<String, Object?> _choiceQuestion() => <String, Object?>{
  'type': 'choice',
  'stem': 'Which form means travel?',
  'options': ['commute', 'arrive'],
  'answers': ['commute'],
  'explanation': null,
  'caseSensitive': null,
  'formKey': null,
};

JsonSchema _schemaValidator() => JsonSchema.create(wordQuestionsJsonSchema());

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
