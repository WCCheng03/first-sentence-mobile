/// Provider-facing schemas for the three decomposed word-generation outputs.
///
/// Every object uses [strictObject], which makes `required` exactly match
/// `properties` and forbids additional properties. Optional values are
/// explicit `null` because strict structured-output modes reject omitted
/// properties. Semantic limits stay in the decoders: `minItems`, `maxItems`,
/// `pattern` and similar keywords make strict providers reject the request.
Map<String, Object?> wordCoreJsonSchema() => strictObject(
  properties: {
    'headword': _stringSchema(),
    'reading': _nullable(_stringSchema()),
    'partOfSpeech': _nullable(_stringSchema()),
    'definitions': _arraySchema(_stringSchema()),
    'examples': _arraySchema(
      strictObject(
        properties: {
          'text': _stringSchema(),
          'translation': _nullable(_stringSchema()),
        },
      ),
    ),
    'senseKey': _stringSchema(),
    'baseForm': strictObject(
      properties: {
        'text': _stringSchema(),
        'label': _nullable(_stringSchema()),
      },
    ),
    'alternateForms': _arraySchema(
      strictObject(
        properties: {
          'key': _stringSchema(),
          'text': _stringSchema(),
          'label': _nullable(_stringSchema()),
        },
      ),
    ),
  },
);

Map<String, Object?> wordQuestionsJsonSchema() =>
    strictObject(properties: {'questions': _arraySchema(_questionSchema())});

Map<String, Object?> wordReviewJsonSchema() => strictObject(
  properties: {
    'verdict': _enumSchema(const ['ok', 'fixable']),
    'findings': _arraySchema(
      strictObject(
        properties: {
          'code': _enumSchema(const [
            'meaningMismatch',
            'formMismatch',
            'questionCoverage',
            'answerMismatch',
            'contextMismatch',
            'other',
          ]),
          'formKey': _nullable(_stringSchema()),
          'questionIndex': _nullable({'type': 'integer'}),
        },
      ),
    ),
  },
);

Map<String, Object?> _questionSchema() => strictObject(
  properties: {
    'type': _enumSchema(const ['choice', 'fill_blank', 'dictation']),
    'stem': _stringSchema(),
    'options': _nullable(_arraySchema(_stringSchema())),
    'answers': _arraySchema(_stringSchema()),
    'explanation': _nullable(_stringSchema()),
    'caseSensitive': _nullable({'type': 'boolean'}),
    'formKey': _nullable(_stringSchema()),
  },
);

Map<String, Object?> strictObject({required Map<String, Object?> properties}) =>
    {
      'type': 'object',
      'additionalProperties': false,
      'required': properties.keys.toList(growable: false),
      'properties': properties,
    };

Map<String, Object?> _enumSchema(List<String> values) => {
  'type': 'string',
  'enum': List<String>.unmodifiable(values),
};

Map<String, Object?> _stringSchema() => {'type': 'string'};

Map<String, Object?> _arraySchema(Map<String, Object?> items) => {
  'type': 'array',
  'items': items,
};

Map<String, Object?> _nullable(Map<String, Object?> schema) => {
  'anyOf': [
    schema,
    {'type': 'null'},
  ],
};
