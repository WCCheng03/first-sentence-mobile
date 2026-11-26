import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_component_schemas.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_core_decoder.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/learning_errors.dart';

void main() {
  group('word component schemas', () {
    test('word core schema is strict and keeps every property required', () {
      _expectOpenAiStrict(wordCoreJsonSchema());

      final properties = (wordCoreJsonSchema()['properties']! as Map).keys
          .cast<String>()
          .toSet();
      expect(properties, {
        'headword',
        'reading',
        'partOfSpeech',
        'definitions',
        'examples',
        'senseKey',
        'baseForm',
        'alternateForms',
      });
    });

    test('word core schema requires optional fields to be nullable', () {
      final properties =
          wordCoreJsonSchema()['properties']! as Map<String, Object?>;

      for (final key in const ['reading', 'partOfSpeech']) {
        final variants = (properties[key]! as Map)['anyOf'] as List<Object?>;
        expect(
          variants.any(
            (variant) => (variant as Map<String, Object?>)['type'] == 'null',
          ),
          isTrue,
          reason: '$key must accept explicit null',
        );
      }
      final baseForm = properties['baseForm']! as Map<String, Object?>;
      final baseProperties = baseForm['properties']! as Map<String, Object?>;
      final labelVariants =
          (baseProperties['label']! as Map)['anyOf'] as List<Object?>;
      expect(
        labelVariants.any(
          (variant) => (variant as Map<String, Object?>)['type'] == 'null',
        ),
        isTrue,
      );
    });

    test('word questions schema has a strict object at every level', () {
      _expectOpenAiStrict(wordQuestionsJsonSchema());
    });

    test('word review schema has a strict object at every level', () {
      _expectOpenAiStrict(wordReviewJsonSchema());
    });
  });

  group('WordCoreDecoder', () {
    test('decoder maps the structured core without a chunk wrapper', () {
      final core = const WordCoreDecoder().decode(validCoreJson());

      expect(core.headword, 'commute');
      expect(core.reading, '/kəˈmjuːt/');
      expect(core.partOfSpeech, 'verb');
      expect(core.definitions, ['通勤；往返于工作地点']);
      expect(core.examples.single.text, 'She commutes to work by train.');
      expect(core.examples.single.translation, '她坐火车通勤。');
      expect(core.senseKey, 'travel-to-work');
      expect(core.baseForm.key, 'base');
      expect(core.baseForm.text, 'commute');
      expect(core.alternateForms.single.key, 'third_person');
      expect(core.alternateForms.single.text, 'commutes');
      expect(core.alternateForms.single.label, '第三人称单数');
    });

    test('decoder rejects an invalid sense key at the senseKey path', () {
      final json = validCoreJson();
      json['senseKey'] = 'Travel-To-Work';

      try {
        const WordCoreDecoder().decode(json);
        fail('Expected the invalid sense key to be rejected.');
      } on LearningFormatException catch (error) {
        expect(error.errors.single.path, 'senseKey');
      }
    });

    test('decoder rejects a base form that differs from the headword', () {
      final json = validCoreJson();
      (json['baseForm']! as Map<String, Object?>)['text'] = 'different';

      try {
        const WordCoreDecoder().decode(json);
        fail('Expected the mismatched base form to be rejected.');
      } on LearningFormatException catch (error) {
        expect(error.errors.single.path, 'baseForm');
      }
    });

    test('decoder rejects a duplicate alternate form key', () {
      final json = validCoreJson();
      (json['alternateForms']! as List<Object?>).add(<String, Object?>{
        'key': 'third_person',
        'text': 'commuted',
        'label': null,
      });

      try {
        const WordCoreDecoder().decode(json);
        fail('Expected the duplicate form key to be rejected.');
      } on LearningFormatException catch (error) {
        expect(error.errors.single.path, 'alternateForms[1].key');
      }
    });

    test('decoder rejects an unknown field without echoing its content', () {
      final json = validCoreJson();
      json['TOP SECRET PROVIDER FIELD'] = 'TOP SECRET PROVIDER VALUE';

      try {
        const WordCoreDecoder().decode(json);
        fail('Expected the unknown field to be rejected.');
      } on LearningFormatException catch (error) {
        final diagnostics = error.errors
            .map((issue) => '${issue.path}: ${issue.message}')
            .join('\n');
        expect(diagnostics, isNot(contains('TOP SECRET')));
      }
    });

    test('decoder accepts a JSON string inside one Markdown fence', () {
      final source = '```json\n${jsonEncode(validCoreJson())}\n```';

      final core = const WordCoreDecoder().decode(source);

      expect(core.headword, 'commute');
    });

    test('decoder rejects a malformed JSON string with fixed diagnostics', () {
      try {
        const WordCoreDecoder().decode('{TOP SECRET PROVIDER BODY');
        fail('Expected malformed JSON to be rejected.');
      } on LearningFormatException catch (error) {
        final diagnostics = error.errors
            .map((issue) => '${issue.path}: ${issue.message}')
            .join('\n');
        expect(diagnostics, isNot(contains('TOP SECRET')));
      }
    });

    test('decoder rejects a non-object JSON root', () {
      expect(
        () => const WordCoreDecoder().decode('[]'),
        throwsA(isA<LearningFormatException>()),
      );
    });
  });
}

Map<String, Object?> validCoreJson() => <String, Object?>{
  'headword': 'commute',
  'reading': '/kəˈmjuːt/',
  'partOfSpeech': 'verb',
  'definitions': ['通勤；往返于工作地点'],
  'examples': [
    {'text': 'She commutes to work by train.', 'translation': '她坐火车通勤。'},
  ],
  'senseKey': 'travel-to-work',
  'baseForm': {'text': 'commute', 'label': null},
  'alternateForms': <Object?>[
    {'key': 'third_person', 'text': 'commutes', 'label': '第三人称单数'},
  ],
};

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
