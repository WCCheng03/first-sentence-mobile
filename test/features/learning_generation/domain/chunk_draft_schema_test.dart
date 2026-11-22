import 'package:flutter_test/flutter_test.dart';
import 'package:json_schema/json_schema.dart';
import 'package:first_sentence_mobile/features/learning_generation/domain/chunk_draft_schema.dart';

void main() {
  group('chunkDraftJsonSchema', () {
    test('schema requires strict objects and allows empty words', () {
      final schema = chunkDraftJsonSchema();

      expect(schema['additionalProperties'], isFalse);
      final words = schema['properties']! as Map<String, Object?>;
      final wordArray = words['words']! as Map<String, Object?>;
      expect(wordArray['type'], 'array');
    });

    test('every object schema is strict', () {
      _expectEveryObjectStrict(chunkDraftJsonSchema());
    });

    test('schema satisfies the OpenAI strict object contract', () {
      _expectOpenAiStrict(chunkDraftJsonSchema());
    });

    test('schema omits application-owned fields', () {
      final schema = chunkDraftJsonSchema();
      final properties = schema['properties']! as Map<String, Object?>;

      expect(
        properties.keys,
        isNot(
          contains(
            anyOf(
              'id',
              'packId',
              'source',
              'schemaVersion',
              'contentHash',
              'tags',
            ),
          ),
        ),
      );
    });

    test('schema validates a populated chunk and an empty word list', () {
      final validator = JsonSchema.create(chunkDraftJsonSchema());

      expect(validator.validate(_validChunkMap()).isValid, isTrue);

      final emptyWords = _validChunkMap()..['words'] = <Object?>[];
      expect(validator.validate(emptyWords).isValid, isTrue);
    });

    test('schema omits domain from the word contract', () {
      final schema = chunkDraftJsonSchema();
      final wordSchema =
          (((schema['properties']! as Map<String, Object?>)['words']!
                  as Map<String, Object?>)['items']!
              as Map<String, Object?>);
      final properties = wordSchema['properties']! as Map<String, Object?>;

      expect(properties, isNot(contains('domain')));

      final withLegacyDomain = _validChunkMap();
      final word =
          ((withLegacyDomain['words']! as List<Object?>).first
              as Map<String, Object?>);
      word['domain'] = '旅行出行';
      expect(
        JsonSchema.create(schema).validate(withLegacyDomain).isValid,
        isFalse,
      );
    });

    test('schema leaves semantic question constraints to the decoder', () {
      final validator = JsonSchema.create(chunkDraftJsonSchema());
      final chunk = _validChunkMap();
      _firstQuestion(chunk)['options'] = <String>[];

      expect(validator.validate(chunk).isValid, isTrue);
    });
    test('schema rejects unsupported question types', () {
      final validator = JsonSchema.create(chunkDraftJsonSchema());
      final chunk = _validChunkMap();
      _firstQuestion(chunk)['type'] = 'open_text';

      expect(validator.validate(chunk).isValid, isFalse);
    });

    test('schema accepts explicit null formKey for a general question', () {
      final validator = JsonSchema.create(chunkDraftJsonSchema());
      final chunk = _validChunkMap();
      final questions = _questions(chunk);
      questions[0] = <String, Object?>{...questions[0], 'formKey': null};

      expect(validator.validate(chunk).isValid, isTrue);
    });

    test('schema requires a structured base form', () {
      final validator = JsonSchema.create(chunkDraftJsonSchema());
      final chunk = _validChunkMap();
      final word =
          (chunk['words']! as List<Object?>).first as Map<String, Object?>;
      word.remove('baseForm');

      expect(validator.validate(chunk).isValid, isFalse);
    });

    test('schema requires labels in structured form objects', () {
      final validator = JsonSchema.create(chunkDraftJsonSchema());
      final chunk = _validChunkMap();
      final word =
          (chunk['words']! as List<Object?>).first as Map<String, Object?>;
      final baseForm = word['baseForm']! as Map<String, Object?>;
      baseForm.remove('label');
      final alternate =
          (word['alternateForms']! as List<Object?>).first
              as Map<String, Object?>;
      alternate.remove('label');

      expect(validator.validate(chunk).isValid, isFalse);
    });

    test('schema rejects legacy forms in model output', () {
      final chunk = _validChunkMap();
      final word =
          (chunk['words']! as List<Object?>).first as Map<String, Object?>;
      word['forms'] = <Object?>[];

      expect(
        JsonSchema.create(chunkDraftJsonSchema()).validate(chunk).isValid,
        isFalse,
      );
    });

    test('schema rejects unknown fields and missing required word data', () {
      final validator = JsonSchema.create(chunkDraftJsonSchema());

      final withRootMetadata = _validChunkMap()..['schemaVersion'] = 1;
      expect(validator.validate(withRootMetadata).isValid, isFalse);

      final withWordTags = _validChunkMap();
      final word =
          ((withWordTags['words']! as List<Object?>).first
              as Map<String, Object?>);
      word['tags'] = <String>['a1'];
      expect(validator.validate(withWordTags).isValid, isFalse);

      final missingQuestions = _validChunkMap();
      final missingWord =
          ((missingQuestions['words']! as List<Object?>).first
              as Map<String, Object?>);
      missingWord.remove('questions');
      expect(validator.validate(missingQuestions).isValid, isFalse);
    });
  });
}

void _expectOpenAiStrict(Object? node) {
  if (node is Map) {
    if (node['type'] == 'object') {
      final properties =
          (node['properties'] as Map?)?.keys.cast<String>().toSet() ?? {};
      final required =
          (node['required'] as List?)?.cast<String>().toSet() ?? {};
      expect(
        required,
        properties,
        reason: 'every property must be required for OpenAI strict mode',
      );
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
      expect(
        node.containsKey(keyword),
        isFalse,
        reason: 'OpenAI strict mode does not support $keyword',
      );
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

Matcher anyOf(
  Object first,
  Object second,
  Object third,
  Object fourth,
  Object fifth,
  Object sixth,
) => predicate<Object?>(
  (value) =>
      value == first ||
      value == second ||
      value == third ||
      value == fourth ||
      value == fifth ||
      value == sixth,
  'one of the application-owned fields',
);

Map<String, Object?> _validChunkMap() => {
  'title': '旅行英语',
  'description': '从旅行资料生成的英语学习包',
  'language': {'code': 'en', 'name': '英语', 'nativeName': 'English'},
  'words': [
    {
      'headword': 'commute',
      'reading': '/kəˈmjuːt/',
      'partOfSpeech': 'verb',
      'definitions': ['通勤；往返于工作地点'],
      'examples': [
        {'text': 'She commutes to work by train.', 'translation': '她坐火车通勤。'},
      ],
      'senseKey': 'travel-to-work',
      'baseForm': {'text': 'commute', 'label': '原形'},
      'alternateForms': [
        {'key': 'alternate', 'text': 'commutes', 'label': '其他形式'},
      ],
      'questions': <Map<String, Object?>>[
        {
          'type': 'choice',
          'stem': '“commute”最接近哪个意思？',
          'options': ['通勤', '住宿', '出发', '到达'],
          'answers': ['通勤'],
          'explanation': null,
          'caseSensitive': null,
          'formKey': null,
        },
        {
          'type': 'fill_blank',
          'stem': 'I ___ by train.',
          'options': null,
          'answers': ['commute'],
          'explanation': null,
          'caseSensitive': false,
          'formKey': 'base',
        },
        {
          'type': 'dictation',
          'stem': '听写这个单词。',
          'options': null,
          'answers': ['commute'],
          'explanation': null,
          'caseSensitive': false,
          'formKey': 'base',
        },
        {
          'type': 'fill_blank',
          'stem': 'She ___ to work.',
          'options': null,
          'answers': ['commutes'],
          'explanation': null,
          'caseSensitive': false,
          'formKey': 'alternate',
        },
        {
          'type': 'dictation',
          'stem': '听写这个形式。',
          'options': null,
          'answers': ['commutes'],
          'explanation': null,
          'caseSensitive': false,
          'formKey': 'alternate',
        },
      ],
    },
  ],
};
Map<String, Object?> _firstQuestion(Map<String, Object?> chunk) =>
    _questions(chunk).first;

List<Map<String, Object?>> _questions(Map<String, Object?> chunk) {
  final word = (chunk['words']! as List<Object?>).first as Map<String, Object?>;
  return (word['questions']! as List<Object?>).cast<Map<String, Object?>>();
}
