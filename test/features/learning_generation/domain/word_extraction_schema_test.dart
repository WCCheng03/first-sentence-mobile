import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/word_extraction_schema.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_schema.dart';

void main() {
  group('wordGenerationJsonSchema', () {
    test('delegates to the v3 chunk-draft provider contract', () {
      expect(wordGenerationJsonSchema(), chunkDraftJsonSchema());
    });

    test('schema validates a one-word v3 draft output', () {
      final validator = JsonSchema.create(wordGenerationJsonSchema());

      expect(validator.validate(_validV3WordDraftMap()).isValid, isTrue);
    });
  });

  group('wordExtractionJsonSchema', () {
    test('schema requires strict objects and allows empty words', () {
      final schema = wordExtractionJsonSchema();

      expect(schema['additionalProperties'], isFalse);
      final words = schema['properties']! as Map<String, Object?>;
      final wordArray = words['words']! as Map<String, Object?>;
      expect(wordArray['type'], 'array');
    });

    test('every object schema is strict', () {
      _expectEveryObjectStrict(wordExtractionJsonSchema());
    });

    test('schema satisfies the OpenAI strict object contract', () {
      _expectOpenAiStrict(wordExtractionJsonSchema());
    });

    test('schema validates a populated extraction and an empty word list', () {
      final validator = JsonSchema.create(wordExtractionJsonSchema());

      expect(validator.validate(_validExtractionMap()).isValid, isTrue);

      final emptyWords = _validExtractionMap()..['words'] = <Object?>[];
      expect(validator.validate(emptyWords).isValid, isTrue);
    });

    test('schema accepts null optional hints and nativeName', () {
      final validator = JsonSchema.create(wordExtractionJsonSchema());
      final extraction = _validExtractionMap();
      (extraction['language']! as Map<String, Object?>)['nativeName'] = null;
      final word =
          (extraction['words']! as List<Object?>).first as Map<String, Object?>;
      word['senseHint'] = null;
      word['formHint'] = null;

      expect(validator.validate(extraction).isValid, isTrue);
    });

    test('schema rejects unknown fields and missing required word data', () {
      final validator = JsonSchema.create(wordExtractionJsonSchema());

      final withRootMetadata = _validExtractionMap()..['schemaVersion'] = 1;
      expect(validator.validate(withRootMetadata).isValid, isFalse);

      final missingHeadword = _validExtractionMap();
      final word =
          (missingHeadword['words']! as List<Object?>).first
              as Map<String, Object?>;
      word.remove('headword');
      expect(validator.validate(missingHeadword).isValid, isFalse);

      final missingHint = _validExtractionMap();
      final hintWord =
          (missingHint['words']! as List<Object?>).first
              as Map<String, Object?>;
      hintWord.remove('formHint');
      expect(validator.validate(missingHint).isValid, isFalse);
    });

    test('schema leaves semantic constraints to the decoder', () {
      final validator = JsonSchema.create(wordExtractionJsonSchema());
      final extraction = _validExtractionMap();
      final word =
          (extraction['words']! as List<Object?>).first as Map<String, Object?>;
      word['headword'] = '';
      extraction['words'] = <Object?>[
        ...extraction['words']! as List<Object?>,
        ...List<Object?>.generate(
          25,
          (index) => <String, Object?>{
            'headword': 'word$index',
            'senseHint': null,
            'formHint': null,
          },
        ),
      ];

      expect(validator.validate(extraction).isValid, isTrue);
    });
  });
}

void _expectOpenAiStrict(Map<String, Object?> schema) {
  if (schema['type'] == 'object') {
    expect(schema['additionalProperties'], isFalse);
    expect(schema.containsKey('required'), isTrue);
    final properties = schema['properties']! as Map<String, Object?>;
    expect(schema['required'], properties.keys.toList());
    for (final value in properties.values) {
      _expectOpenAiStrict((value as Map).cast<String, Object?>());
    }
  } else if (schema.containsKey('anyOf')) {
    for (final value in schema['anyOf']! as List<Object?>) {
      _expectOpenAiStrict((value as Map).cast<String, Object?>());
    }
  } else if (schema.containsKey('items')) {
    _expectOpenAiStrict((schema['items'] as Map).cast<String, Object?>());
  }
}

void _expectEveryObjectStrict(Object? node) {
  if (node is Map<String, Object?>) {
    if (node['type'] == 'object') {
      expect(node['additionalProperties'], isFalse);
    }
    for (final value in node.values) {
      _expectEveryObjectStrict(value);
    }
  } else if (node is List<Object?>) {
    for (final value in node) {
      _expectEveryObjectStrict(value);
    }
  } else if (node is Map) {
    if (node['type'] == 'object') {
      expect(node['additionalProperties'], isFalse);
    }
    for (final value in node.values) {
      _expectEveryObjectStrict(value);
    }
  } else if (node is List) {
    for (final value in node) {
      _expectEveryObjectStrict(value);
    }
  }
}

Map<String, Object?> _validExtractionMap() => {
  'title': '旅行英语',
  'description': '从旅行资料生成的英语学习包',
  'language': <String, Object?>{
    'code': 'en',
    'name': '英语',
    'nativeName': 'English',
  },
  'words': [
    <String, Object?>{
      'headword': 'commute',
      'senseHint': '通勤；往返于工作地点',
      'formHint': 'commutes',
    },
    <String, Object?>{
      'headword': 'reservation',
      'senseHint': '预订',
      'formHint': null,
    },
  ],
};

Map<String, Object?> _validV3WordDraftMap() => {
  'title': '旅行英语',
  'description': '从旅行资料生成的英语学习包',
  'language': <String, Object?>{
    'code': 'en',
    'name': '英语',
    'nativeName': 'English',
  },
  'words': [
    <String, Object?>{
      'headword': 'commute',
      'reading': '/kəˈmjuːt/',
      'partOfSpeech': 'noun',
      'definitions': ['通勤；往返于工作地点'],
      'examples': [
        <String, Object?>{
          'text': 'She commutes by train.',
          'translation': '她乘火车通勤。',
        },
      ],
      'senseKey': 'commute-sense',
      'baseForm': <String, Object?>{'text': 'commute', 'label': '原形'},
      'alternateForms': <Object?>[],
      'questions': [
        <String, Object?>{
          'type': 'choice',
          'stem': '“commute”最接近哪个意思？',
          'options': ['通勤', '其他'],
          'answers': ['通勤'],
          'explanation': null,
          'caseSensitive': null,
          'formKey': null,
        },
      ],
    },
  ],
};
