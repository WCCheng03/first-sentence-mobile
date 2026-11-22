/// JSON Schema describing one model-generated learning material chunk.
///
/// This is the provider-facing contract. OpenAI strict structured outputs
/// require every object property to be listed in `required` and use
/// `additionalProperties: false`. Optional values are therefore emitted as
/// explicit `null`, never omitted; [ChunkDraftDecoder] additionally tolerates
/// missing optional fields for locally assembled drafts.
///
/// Semantic constraints (non-empty strings, form-key syntax, question shapes,
/// item counts) stay in [ChunkDraftDecoder]. Strict mode does not support
/// `pattern`, `minItems`, `maxItems` or `uniqueItems`, and adding them makes
/// providers reject the request with 400/422, which pushes the call onto the
/// plain-JSON fallback. Both decisions are locked by
/// `chunk_draft_schema_test.dart`.
Map<String, Object?> chunkDraftJsonSchema() {
  return _objectSchema(
    properties: {
      'title': _stringSchema(),
      'description': _stringSchema(),
      'language': _objectSchema(
        properties: {
          'code': _stringSchema(),
          'name': _stringSchema(),
          'nativeName': _nullable(_stringSchema()),
        },
      ),
      'words': _arraySchema(_wordSchema()),
    },
  );
}

Map<String, Object?> _wordSchema() => _objectSchema(
  properties: {
    'headword': _stringSchema(),
    'reading': _nullable(_stringSchema()),
    'partOfSpeech': _nullable(_stringSchema()),
    'definitions': _arraySchema(_stringSchema()),
    'examples': _arraySchema(
      _objectSchema(
        properties: {
          'text': _stringSchema(),
          'translation': _nullable(_stringSchema()),
        },
      ),
    ),
    'senseKey': _stringSchema(),
    'baseForm': _objectSchema(
      properties: {
        'text': _stringSchema(),
        'label': _nullable(_stringSchema()),
      },
    ),
    'alternateForms': _arraySchema(
      _objectSchema(
        properties: {
          'key': _stringSchema(),
          'text': _stringSchema(),
          'label': _nullable(_stringSchema()),
        },
      ),
    ),
    'questions': _arraySchema(_questionSchema()),
  },
);

Map<String, Object?> _questionSchema() => _objectSchema(
  properties: {
    'type': {
      'type': 'string',
      'enum': const ['choice', 'fill_blank', 'dictation'],
    },
    'stem': _stringSchema(),
    'options': _nullable(_arraySchema(_stringSchema())),
    'answers': _arraySchema(_stringSchema()),
    'explanation': _nullable(_stringSchema()),
    'caseSensitive': _nullable({'type': 'boolean'}),
    'formKey': _nullable(_stringSchema()),
  },
);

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

Map<String, Object?> _objectSchema({
  required Map<String, Object?> properties,
}) => {
  'type': 'object',
  'additionalProperties': false,
  'required': properties.keys.toList(growable: false),
  'properties': properties,
};
