import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_responses_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

final responsesProfile = LlmProfile(
  id: 'profile-1',
  spaceId: SpaceId.guest(),
  displayName: 'OpenAI Responses',
  protocol: LlmProtocol.openAiResponses,
  baseUrl: 'https://api.openai.com/v1',
  endpointPath: 'responses',
  modelId: 'gpt-test',
  authHeaderName: 'Authorization',
  authValueTemplate: 'Bearer {{apiKey}}',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

const messages = [
  LlmMessage(LlmRole.system, 'be concise'),
  LlmMessage(LlmRole.user, 'hello'),
];

ResponseBody sseBody(String body) => ResponseBody.fromString(
  body,
  200,
  headers: {
    Headers.contentTypeHeader: ['text/event-stream'],
  },
);

void main() {
  test(
    'streams only output_text deltas and sends only allowed body keys',
    () async {
      final transport = RecordingAdapter(
        (_) async => sseBody(
          'event: response.output_text.delta\n'
          'data: {"type":"response.output_text.delta","delta":"Hi"}\n\n'
          'event: response.completed\n'
          'data: {"type":"response.completed","response":{"status":"completed"}}\n\n',
        ),
      );
      final adapter = OpenAiResponsesAdapter(testDio(transport));

      final text = await adapter
          .stream(
            profile: responsesProfile,
            apiKey: 'key-123',
            messages: const [
              LlmMessage(LlmRole.system, 'be concise'),
              LlmMessage(LlmRole.user, 'hello'),
            ],
          )
          .join();

      expect(text, 'Hi');
      final body = transport.lastJsonBody;
      expect(body.keys.toSet(), {
        'model',
        'input',
        'stream',
        'store',
        'instructions',
      });
      expect(body['model'], 'gpt-test');
      expect(body['stream'], isTrue);
      expect(body['store'], isFalse);
      expect(body['instructions'], 'be concise');
      expect(body['input'], [
        {'role': 'user', 'content': 'hello'},
      ]);
      expect(transport.lastOptions.headers['Authorization'], 'Bearer key-123');
      expect(
        transport.lastOptions.uri.toString(),
        'https://api.openai.com/v1/responses',
      );
      expect(transport.lastOptions.responseType, ResponseType.stream);
    },
  );

  test(
    'non-system messages keep order without merging or synthetic turns',
    () async {
      final transport = RecordingAdapter(
        (_) async => sseBody(
          'data: {"type":"response.output_text.delta","delta":"ok"}\n\n'
          'data: {"type":"response.completed"}\n\n',
        ),
      );
      await OpenAiResponsesAdapter(testDio(transport))
          .stream(
            profile: responsesProfile,
            apiKey: 'k',
            messages: const [
              LlmMessage(LlmRole.user, 'one'),
              LlmMessage(LlmRole.user, 'two'),
              LlmMessage(LlmRole.assistant, 'three'),
            ],
          )
          .join();
      final body = transport.lastJsonBody;
      expect(body.containsKey('instructions'), isFalse);
      expect(body['input'], [
        {'role': 'user', 'content': 'one'},
        {'role': 'user', 'content': 'two'},
        {'role': 'assistant', 'content': 'three'},
      ]);
    },
  );

  test(
    'bad frames and non-text events are ignored; no text is invalidResponse',
    () async {
      final bad = RecordingAdapter(
        (_) async => sseBody(
          'data: not-json\n\n'
          'data: {"type":"response.created"}\n\n'
          'data: {"type":"response.output_text.delta","delta":42}\n\n'
          'data: {"type":"response.output_text.delta","delta":""}\n\n'
          'data: {"type":"response.output_text.delta","delta":"valid"}\n\n'
          'data: {"type":"response.completed"}\n\n',
        ),
      );
      expect(
        await OpenAiResponsesAdapter(testDio(bad))
            .stream(profile: responsesProfile, apiKey: 'k', messages: messages)
            .join(),
        'valid',
      );

      for (final body in ['', 'data: {"type":"response.completed"}\n\n']) {
        final empty = RecordingAdapter((_) async => sseBody(body));
        await expectLater(
          OpenAiResponsesAdapter(testDio(empty))
              .stream(
                profile: responsesProfile,
                apiKey: 'k',
                messages: messages,
              )
              .drain<void>(),
          throwsA(
            isA<LlmException>().having(
              (e) => e.kind,
              'kind',
              LlmFailureKind.invalidResponse,
            ),
          ),
        );
      }
    },
  );

  test('response.incomplete is a normal end that keeps text', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'data: {"type":"response.output_text.delta","delta":"partial"}\n\n'
        'data: {"type":"response.incomplete","response":{"status":"incomplete"}}\n\n',
      ),
    );
    expect(
      await OpenAiResponsesAdapter(testDio(transport))
          .stream(profile: responsesProfile, apiKey: 'k', messages: messages)
          .join(),
      'partial',
    );
  });

  test('stream error events and response.failed map error codes and throw even after text', () async {
    final cases = <String, LlmFailureKind>{
      'invalid_api_key': LlmFailureKind.unauthorized,
      'rate_limit_exceeded': LlmFailureKind.rateLimited,
      'server_error': LlmFailureKind.server,
      'model_not_found': LlmFailureKind.modelOrEndpointNotFound,
      'mystery_code': LlmFailureKind.invalidResponse,
    };
    for (final entry in cases.entries) {
      final transport = RecordingAdapter(
        (_) async => sseBody(
          'data: {"type":"response.output_text.delta","delta":"half"}\n\n'
          'event: response.failed\n'
          'data: {"type":"response.failed","response":{"status":"failed",'
          '"error":{"code":"${entry.key}","message":"ignored"}}}\n\n',
        ),
      );
      final emitted = <String>[];
      await expectLater(
        OpenAiResponsesAdapter(testDio(transport))
            .stream(profile: responsesProfile, apiKey: 'k', messages: messages)
            .forEach(emitted.add),
        throwsA(isA<LlmException>().having((e) => e.kind, 'kind', entry.value)),
      );
      expect(emitted, ['half']);

      final sseError = RecordingAdapter(
        (_) async => sseBody(
          'event: error\n'
          'data: {"type":"error","error":{"code":"${entry.key}"}}\n\n',
        ),
      );
      await expectLater(
        OpenAiResponsesAdapter(testDio(sseError))
            .stream(profile: responsesProfile, apiKey: 'k', messages: messages)
            .drain<void>(),
        throwsA(isA<LlmException>().having((e) => e.kind, 'kind', entry.value)),
      );
    }
  });

  test('documented top-level SSE error event code is classified', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'event: error\n'
        'data: {"type":"error","code":"rate_limit_exceeded",'
        '"message":"ignored","param":null,"sequence_number":3}\n\n',
      ),
    );
    await expectLater(
      OpenAiResponsesAdapter(testDio(transport))
          .stream(profile: responsesProfile, apiKey: 'k', messages: messages)
          .drain<void>(),
      throwsA(
        isA<LlmException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.rateLimited,
        ),
      ),
    );
  });

  test('complete parses output_text content from message items', () async {
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'status': 'completed',
        'output': [
          {'type': 'reasoning', 'summary': []},
          {
            'type': 'message',
            'role': 'assistant',
            'content': [
              {'type': 'output_text', 'text': 'Hel'},
              {'type': 'output_text', 'text': 'lo'},
            ],
          },
        ],
      }, 200),
    );
    final token = CancelToken();
    final text = await OpenAiResponsesAdapter(testDio(transport)).complete(
      profile: responsesProfile,
      apiKey: 'k',
      messages: messages,
      cancelToken: token,
    );
    expect(text, 'Hello');
    expect(transport.lastOptions.data.keys.toSet(), {
      'model',
      'input',
      'stream',
      'store',
      'instructions',
    });
    expect(transport.lastJsonBody['stream'], isFalse);
    expect(transport.lastJsonBody['store'], isFalse);
    expect(transport.lastOptions.cancelToken, same(token));
  });

  test('complete maps failed status and rejects empty output', () async {
    final failed = RecordingAdapter(
      (_) async => jsonBody({
        'status': 'failed',
        'error': {'code': 'rate_limit_exceeded', 'message': 'nope'},
        'output': [],
      }, 200),
    );
    await expectLater(
      OpenAiResponsesAdapter(testDio(failed))
          .complete(profile: responsesProfile, apiKey: 'k', messages: messages),
      throwsA(
        isA<LlmException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.rateLimited,
        ),
      ),
    );

    for (final data in [
      {'status': 'completed', 'output': []},
      {
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': ''},
            ],
          },
        ],
      },
    ]) {
      final empty = RecordingAdapter((_) async => jsonBody(data, 200));
      await expectLater(
        OpenAiResponsesAdapter(
          testDio(empty),
        ).complete(profile: responsesProfile, apiKey: 'k', messages: messages),
        throwsA(
          isA<LlmException>().having(
            (e) => e.kind,
            'kind',
            LlmFailureKind.invalidResponse,
          ),
        ),
      );
    }
  });

  test('jsonSchema mode sends text.format and parses output_text', () async {
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': '{"title":"x"}'},
            ],
          },
        ],
      }, 200),
    );
    final result = await OpenAiResponsesAdapter(testDio(transport))
        .completeStructured(
          profile: responsesProfile,
          apiKey: 'key',
          messages: const [LlmMessage(LlmRole.user, 'generate')],
          schema: const LlmJsonSchema(
            name: 'chunk_draft',
            schema: {'type': 'object'},
          ),
          mode: StructuredOutputMode.jsonSchema,
        );

    final body = transport.lastJsonBody;
    expect(body['text'], {
      'format': {
        'type': 'json_schema',
        'name': 'chunk_draft',
        'strict': true,
        'schema': {'type': 'object'},
      },
    });
    expect(body['stream'], isFalse);
    expect(body['store'], isFalse);
    expect(body.containsKey('tools'), isFalse);
    expect(result.value, {'title': 'x'});
    expect(result.rawText, '{"title":"x"}');
    expect(result.outputMode, StructuredOutputMode.jsonSchema);
    expect(result.finishReason, StructuredLlmFinishReason.stop);
  });

  test(
    'toolCall mode sends flat tools and parses function_call arguments',
    () async {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'status': 'completed',
          'output': [
            {
              'type': 'function_call',
              'name': 'chunk_draft',
              'arguments': '{"title":"from-tool"}',
            },
          ],
        }, 200),
      );
      final result = await OpenAiResponsesAdapter(testDio(transport))
          .completeStructured(
            profile: responsesProfile,
            apiKey: 'key',
            messages: const [LlmMessage(LlmRole.user, 'return JSON')],
            schema: const LlmJsonSchema(
              name: 'chunk_draft',
              schema: {'type': 'object'},
            ),
            mode: StructuredOutputMode.toolCall,
          );

      final body = transport.lastJsonBody;
      expect(body['tools'], [
        {
          'type': 'function',
          'name': 'chunk_draft',
          'description': 'Return the requested JSON object.',
          'parameters': {'type': 'object'},
          'strict': true,
        },
      ]);
      expect(body['tool_choice'], {'type': 'function', 'name': 'chunk_draft'});
      expect(body.containsKey('text'), isFalse);
      expect(result.value, {'title': 'from-tool'});
      expect(result.rawText, '{"title":"from-tool"}');
      expect(result.outputMode, StructuredOutputMode.toolCall);
      expect(result.finishReason, StructuredLlmFinishReason.stop);
    },
  );

  test('jsonObject mode sends text.format json_object', () async {
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': '{"title":"obj"}'},
            ],
          },
        ],
      }, 200),
    );
    final result = await OpenAiResponsesAdapter(testDio(transport))
        .completeStructured(
          profile: responsesProfile,
          apiKey: 'key',
          messages: const [LlmMessage(LlmRole.user, 'return JSON')],
          schema: const LlmJsonSchema(
            name: 'chunk_draft',
            schema: {'type': 'object'},
          ),
          mode: StructuredOutputMode.jsonObject,
        );
    expect(transport.lastJsonBody['text'], {
      'format': {'type': 'json_object'},
    });
    expect(result.value, {'title': 'obj'});
    expect(result.outputMode, StructuredOutputMode.jsonObject);
  });

  test('textJson is a configuration error in the adapter', () async {
    await expectLater(
      OpenAiResponsesAdapter(
        testDio(RecordingAdapter((_) async => jsonBody({}, 200))),
      ).completeStructured(
        profile: responsesProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'return JSON')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.textJson,
      ),
      throwsA(
        isA<LlmException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.configuration,
        ),
      ),
    );
  });

  test('finish reason maps incomplete_details and content filters', () async {
    Future<StructuredLlmResult> runWith(Map<String, Object?> response) async {
      final transport = RecordingAdapter((_) async => jsonBody(response, 200));
      return OpenAiResponsesAdapter(testDio(transport)).completeStructured(
        profile: responsesProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'return JSON')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.jsonSchema,
      );
    }

    expect(
      (await runWith({
        'status': 'incomplete',
        'incomplete_details': {'reason': 'max_output_tokens'},
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': '{"a":1}'},
            ],
          },
        ],
      })).finishReason,
      StructuredLlmFinishReason.length,
    );
    expect(
      (await runWith({
        'status': 'incomplete',
        'incomplete_details': {'reason': 'content_filter'},
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': '{"a":1}'},
            ],
          },
        ],
      })).finishReason,
      StructuredLlmFinishReason.contentFilter,
    );
    expect(
      (await runWith({
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': '{"a":1}'},
            ],
          },
        ],
      })).finishReason,
      StructuredLlmFinishReason.stop,
    );
  });

  test('structured result keeps raw text when JSON is invalid', () async {
    const raw = '{"title": "x",';
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': raw},
            ],
          },
        ],
      }, 200),
    );
    final result = await OpenAiResponsesAdapter(testDio(transport))
        .completeStructured(
          profile: responsesProfile,
          apiKey: 'key',
          messages: const [LlmMessage(LlmRole.user, 'generate')],
          schema: const LlmJsonSchema(
            name: 'chunk_draft',
            schema: {'type': 'object'},
          ),
          mode: StructuredOutputMode.jsonSchema,
        );
    expect(result.value, isNull);
    expect(result.rawText, raw);

    final empty = RecordingAdapter(
      (_) async => jsonBody({'status': 'completed', 'output': []}, 200),
    );
    await expectLater(
      OpenAiResponsesAdapter(testDio(empty)).completeStructured(
        profile: responsesProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'generate')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.jsonSchema,
      ),
      throwsA(
        isA<LlmException>().having(
          (e) => e.kind,
          'kind',
          LlmFailureKind.invalidResponse,
        ),
      ),
    );
  });
}
