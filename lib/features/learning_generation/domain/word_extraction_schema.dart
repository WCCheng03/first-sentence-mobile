import 'chunk_draft_schema.dart';

/// JSON Schema describing one model-generated word extraction.
///
/// This is the provider-facing contract. OpenAI strict structured outputs
/// require every object property to be listed in `required` and use
/// `additionalProperties: false`, so optional values are explicit `null`.
/// Semantic constraints (non-empty strings, word counts) stay in
/// [WordExtractionDecoder]: strict mode does not support `minItems` or
/// `pattern`, and unsupported keywords make providers reject the request.
Map<String, Object?> wordExtractionJsonSchema() {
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
    'senseHint': _nullable(_stringSchema()),
    'formHint': _nullable(_stringSchema()),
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

/// JSON Schema describing one model-generated per-word draft.
///
/// The per-word generation output is a full chunk draft JSON decoded by
/// [ChunkDraftDecoder] (the generator enforces exactly one word via
/// `_requireOneWord`), so the provider contract is exactly the
/// chunk-draft schema. The extraction-specific word shape above only
/// applies to the word-selection stage.
Map<String, Object?> wordGenerationJsonSchema() => chunkDraftJsonSchema();
