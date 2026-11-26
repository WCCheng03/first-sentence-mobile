import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_chat_completions_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/structured_llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

final openAiProfile = LlmProfile(
  id: 'profile-1',
  spaceId: SpaceId.guest(),
  displayName: 'OpenAI',
  protocol: LlmProtocol.openAiChatCompletions,
  baseUrl: 'https://api.openai.com/v1',
  endpointPath: 'chat/completions',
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

OpenAiChatCompletionsAdapter adapterFor(RecordingAdapter transport) =>
    OpenAiChatCompletionsAdapter(testDio(transport));

void main() {
  test(
    'streams OpenAI compatible text and sends only allowed body keys',
    () async {
      final transport = RecordingAdapter(
        (_) async => sseBody(
          'data: {"choices":[{"delta":{"content":"Hi"}}]}\n\n'
          'data: [DONE]\n\n',
        ),
      );
      final adapter = adapterFor(transport);

      final text = await adapter
          .stream(
            profile: openAiProfile,
            apiKey: 'key-123',
            messages: const [LlmMessage(LlmRole.user, 'hello')],
          )
          .join();

      final request = transport.lastOptions;
      expect(text, 'Hi');
      expect(request.data.keys.toSet(), {'model', 'messages', 'stream'});
      expect(request.data['model'], 'gpt-test');
      expect(request.data['stream'], isTrue);
      expect(request.data['messages'], [
        {'role': 'user', 'content': 'hello'},
      ]);
      expect(request.headers['Authorization'], 'Bearer key-123');
      expect(
        request.uri.toString(),
        'https://api.openai.com/v1/chat/completions',
      );
      expect(request.responseType, ResponseType.stream);
    },
  );

  test(
    'bad frames do not hide later text and non-text deltas are ignored',
    () async {
      final transport = RecordingAdapter(
        (_) async => sseBody(
          'data: not-json\n\n'
          'data: {"choices":[]}\n\n'
          'data: {"choices":[{"delta":{"reasoning_content":"hidden"}}]}\n\n'
          'data: {"choices":[{"delta":{"content":""}}]}\n\n'
          'data: {"choices":[{"delta":{"content":42}}]}\n\n'
          'data: {"choices":[{"delta":{"content":"valid"}}]}\n\n'
          'data: [DONE]\n\n',
        ),
      );
      final adapter = adapterFor(transport);

      final text = await adapter
          .stream(profile: openAiProfile, apiKey: 'k', messages: messages)
          .join();

      expect(text, 'valid');
    },
  );

  test('empty or contentless streams are invalidResponse', () async {
    for (final body in ['', 'data: [DONE]\n\n']) {
      final adapter = adapterFor(RecordingAdapter((_) async => sseBody(body)));

      await expectLater(
        adapter
            .stream(profile: openAiProfile, apiKey: 'k', messages: messages)
            .drain<void>(),
        throwsA(
          isA<LlmException>().having(
            (error) => error.kind,
            'kind',
            LlmFailureKind.invalidResponse,
          ),
        ),
      );
    }
  });

  test('complete returns message content and supports cancel token', () async {
    final token = CancelToken();
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'choices': [
          {
            'message': {
              'reasoning_content': 'do not expose',
              'content': 'Hello',
            },
          },
        ],
      }, 200),
    );
    final adapter = adapterFor(transport);

    final text = await adapter.complete(
      profile: openAiProfile,
      apiKey: 'k',
      messages: messages,
      cancelToken: token,
    );

    final request = transport.lastOptions;
    expect(text, 'Hello');
    expect(request.data.keys.toSet(), {'model', 'messages', 'stream'});
    expect(request.data['stream'], isFalse);
    expect(request.data['messages'], [
      {'role': 'system', 'content': 'be concise'},
      {'role': 'user', 'content': 'hello'},
    ]);
    expect(request.cancelToken, same(token));
  });

  test('OpenAI structured request includes a strict JSON schema', () async {
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'choices': [
          {
            'message': {'content': '{"title":"x"}'},
            'finish_reason': 'stop',
          },
        ],
      }, 200),
    );
    final adapter = adapterFor(transport);

    final result = await adapter.completeStructured(
      profile: openAiProfile,
      apiKey: 'key',
      messages: const [LlmMessage(LlmRole.user, 'generate')],
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
      mode: StructuredOutputMode.jsonSchema,
    );

    final body = transport.lastJsonBody;
    expect(body['response_format']['type'], 'json_schema');
    expect(body['response_format']['json_schema']['name'], 'chunk_draft');
    expect(body['response_format']['json_schema']['strict'], isTrue);
    expect(body['response_format']['json_schema']['schema'], {
      'type': 'object',
    });
    expect(body['stream'], isFalse);
    expect(result.value, {'title': 'x'});
    expect(result.rawText, '{"title":"x"}');
    expect(result.outputMode, StructuredOutputMode.jsonSchema);
    expect(result.finishReason, StructuredLlmFinishReason.stop);
  });

  test(
    'OpenAI toolCall mode sends a forced function and parses arguments',
    () async {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'choices': [
            {
              'message': {
                'content': null,
                'tool_calls': [
                  {
                    'id': 'call-1',
                    'type': 'function',
                    'function': {
                      'name': 'chunk_draft',
                      'arguments': '{"title":"from-tool"}',
                    },
                  },
                ],
              },
              'finish_reason': 'tool_calls',
            },
          ],
        }, 200),
      );
      final adapter = adapterFor(transport);

      final result = await adapter.completeStructured(
        profile: openAiProfile,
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
          'function': {
            'name': 'chunk_draft',
            'description': 'Return the requested JSON object.',
            'parameters': {'type': 'object'},
            'strict': true,
          },
        },
      ]);
      expect(body['tool_choice'], {
        'type': 'function',
        'function': {'name': 'chunk_draft'},
      });
      expect(body.containsKey('response_format'), isFalse);
      expect(result.value?['title'], 'from-tool');
      expect(result.rawText, '{"title":"from-tool"}');
      expect(result.outputMode, StructuredOutputMode.toolCall);
      expect(result.finishReason, StructuredLlmFinishReason.stop);
    },
  );

  test('OpenAI jsonObject mode sends response_format json_object', () async {
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'choices': [
          {
            'message': {'content': '{"title":"json-object"}'},
            'finish_reason': 'stop',
          },
        ],
      }, 200),
    );
    final adapter = adapterFor(transport);

    final result = await adapter.completeStructured(
      profile: openAiProfile,
      apiKey: 'key',
      messages: const [LlmMessage(LlmRole.user, 'return JSON')],
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
      mode: StructuredOutputMode.jsonObject,
    );

    final body = transport.lastJsonBody;
    expect(body['response_format'], {'type': 'json_object'});
    expect(body.containsKey('tools'), isFalse);
    expect(result.value, {'title': 'json-object'});
    expect(result.outputMode, StructuredOutputMode.jsonObject);
    expect(result.finishReason, StructuredLlmFinishReason.stop);
  });

  test(
    'StructuredLlmProtocolAdapter caller supplies jsonSchema explicitly',
    () async {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'choices': [
            {
              'message': {'content': '{"title":"interface"}'},
              'finish_reason': 'stop',
            },
          ],
        }, 200),
      );
      final StructuredLlmProtocolAdapter adapter = adapterFor(transport);

      final result = await adapter.completeStructured(
        profile: openAiProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'return JSON')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.jsonSchema,
      );

      expect(transport.lastJsonBody['response_format']['type'], 'json_schema');
      expect(result.value, {'title': 'interface'});
      expect(result.outputMode, StructuredOutputMode.jsonSchema);
      expect(result.finishReason, StructuredLlmFinishReason.stop);
    },
  );

  test('OpenAI finish reasons map to safe structured metadata', () async {
    final cases = {
      'length': StructuredLlmFinishReason.length,
      'content_filter': StructuredLlmFinishReason.contentFilter,
      'unrecognized': StructuredLlmFinishReason.unknown,
    };
    for (final entry in cases.entries) {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'choices': [
            {
              'message': {'content': '{"title":"x"}'},
              'finish_reason': entry.key,
            },
          ],
        }, 200),
      );
      final adapter = adapterFor(transport);

      final result = await adapter.completeStructured(
        profile: openAiProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'return JSON')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.jsonObject,
      );

      expect(result.finishReason, entry.value, reason: entry.key);
    }
  });

  test(
    'complete rejects missing or empty content as invalidResponse',
    () async {
      final responses = [
        <String, Object?>{},
        {
          'choices': [
            {
              'message': {'content': ''},
            },
          ],
        },
        {
          'choices': [
            {
              'message': {'reasoning_content': 'only reasoning'},
            },
          ],
        },
      ];

      for (final response in responses) {
        final adapter = adapterFor(
          RecordingAdapter((_) async => jsonBody(response, 200)),
        );

        await expectLater(
          adapter.complete(
            profile: openAiProfile,
            apiKey: 'k',
            messages: messages,
          ),
          throwsA(
            isA<LlmException>().having(
              (error) => error.kind,
              'kind',
              LlmFailureKind.invalidResponse,
            ),
          ),
        );
      }
    },
  );

  test(
    '401, 404, 429 and 500 map to typed failures without leaking data',
    () async {
      for (final entry in {
        401: LlmFailureKind.unauthorized,
        404: LlmFailureKind.modelOrEndpointNotFound,
        429: LlmFailureKind.rateLimited,
        500: LlmFailureKind.server,
      }.entries) {
        const apiKey = 'secret-key';
        const providerBody = 'provider response body';
        final transport = RecordingAdapter(
          (_) async => jsonBody({
            'error': {'message': '$providerBody $apiKey'},
          }, entry.key),
        );
        final adapter = adapterFor(transport);

        Object? failure;
        try {
          await adapter
              .stream(
                profile: openAiProfile,
                apiKey: apiKey,
                messages: messages,
              )
              .drain<void>();
        } catch (error) {
          failure = error;
        }

        expect(failure, isA<LlmException>());
        final exception = failure! as LlmException;
        expect(exception.kind, entry.value);
        expect(exception.statusCode, entry.key);
        expect(exception.toString(), isNot(contains(apiKey)));
        expect(exception.toString(), isNot(contains(providerBody)));
        expect(transport.requests, hasLength(1));
      }
    },
  );

  test('network and cancellation failures stay safe and typed', () async {
    for (final type in [
      DioExceptionType.connectionError,
      DioExceptionType.connectionTimeout,
      DioExceptionType.receiveTimeout,
    ]) {
      final transport = RecordingAdapter(
        (options) async =>
            throw DioException(requestOptions: options, type: type),
      );
      final adapter = adapterFor(transport);

      await expectLater(
        adapter
            .stream(
              profile: openAiProfile,
              apiKey: 'secret-key',
              messages: messages,
            )
            .drain<void>(),
        throwsA(
          isA<LlmException>().having(
            (error) => error.kind,
            'kind',
            LlmFailureKind.network,
          ),
        ),
      );
    }

    final token = CancelToken();
    token.cancel();
    final transport = RecordingAdapter((_) async => sseBody(''));
    final adapter = adapterFor(transport);

    await expectLater(
      adapter
          .stream(
            profile: openAiProfile,
            apiKey: 'secret-key',
            messages: messages,
            cancelToken: token,
          )
          .drain<void>(),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.cancelled,
        ),
      ),
    );
  });

  test('stream forwards the provided cancel token unchanged', () async {
    final token = CancelToken();
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'data: {"choices":[{"delta":{"content":"Hi"}}]}\n\n'
        'data: [DONE]\n\n',
      ),
    );
    final adapter = adapterFor(transport);

    await adapter
        .stream(
          profile: openAiProfile,
          apiKey: 'k',
          messages: messages,
          cancelToken: token,
        )
        .join();

    expect(transport.lastOptions.cancelToken, same(token));
  });

  test(
    'raw mid-stream transport errors become safe network failures',
    () async {
      const apiKey = 'mid-stream-secret-key';
      const providerBody = 'mid-stream-provider-body';
      Stream<Uint8List> bodyWithTransportError() async* {
        yield Uint8List.fromList(
          utf8.encode(
            'data: {"choices":[{"delta":{"content":"partial"}}]}\n\n',
          ),
        );
        throw SocketException('$providerBody $apiKey');
      }

      final transport = RecordingAdapter(
        (_) async => ResponseBody(
          bodyWithTransportError(),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/event-stream'],
          },
        ),
      );
      final adapter = adapterFor(transport);

      Object? failure;
      try {
        await adapter
            .stream(profile: openAiProfile, apiKey: apiKey, messages: messages)
            .drain<void>();
      } catch (error) {
        failure = error;
      }

      expect(failure, isA<LlmException>());
      final exception = failure! as LlmException;
      expect(exception.kind, LlmFailureKind.network);
      expect(exception.toString(), isNot(contains(apiKey)));
      expect(exception.toString(), isNot(contains(providerBody)));
      expect(transport.requests, hasLength(1));
    },
  );
}
