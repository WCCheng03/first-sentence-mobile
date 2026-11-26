import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/anthropic_messages_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/structured_llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

final anthropicProfile = LlmProfile(
  id: 'profile-1',
  spaceId: SpaceId.guest(),
  displayName: 'Anthropic',
  protocol: LlmProtocol.anthropicMessages,
  baseUrl: 'https://api.anthropic.com/v1',
  endpointPath: 'messages',
  modelId: 'claude-test',
  authHeaderName: 'x-api-key',
  authValueTemplate: '{{apiKey}}',
  anthropicVersion: '2026-10-21',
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

AnthropicMessagesAdapter adapterFor(RecordingAdapter transport) =>
    AnthropicMessagesAdapter(testDio(transport));

void main() {
  test('maps system messages and always supplies a user turn', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n'
        'event: message_stop\n'
        'data: {"type":"message_stop"}\n\n',
      ),
    );
    final adapter = adapterFor(transport);

    await adapter
        .stream(
          profile: anthropicProfile,
          apiKey: 'key',
          messages: const [LlmMessage(LlmRole.system, 'rules')],
        )
        .drain<void>();

    final request = transport.lastOptions;
    expect(request.data.keys.toSet(), {
      'model',
      'max_tokens',
      'messages',
      'stream',
      'system',
    });
    expect(request.data['system'], 'rules');
    expect(request.data['messages'], [
      {'role': 'user', 'content': 'Begin the response as instructed above.'},
    ]);
    expect(request.data['max_tokens'], 4096);
    expect(request.data['stream'], isTrue);
    expect(request.headers['x-api-key'], 'key');
    expect(request.headers['anthropic-version'], isNotEmpty);
    expect(request.uri.toString(), 'https://api.anthropic.com/v1/messages');
    expect(request.responseType, ResponseType.stream);
  });

  test('Anthropic structured request forces tool use', () async {
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'content': [
          {
            'type': 'tool_use',
            'name': 'chunk_draft',
            'input': {'title': 'x'},
          },
        ],
        'stop_reason': 'tool_use',
      }, 200),
    );
    final adapter = adapterFor(transport);

    final result = await adapter.completeStructured(
      profile: anthropicProfile,
      apiKey: 'key',
      messages: const [LlmMessage(LlmRole.user, 'generate')],
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
      mode: StructuredOutputMode.toolCall,
    );

    final body = transport.lastJsonBody;
    expect(body['tools'].single['name'], 'chunk_draft');
    expect(body['tools'].single['input_schema'], {'type': 'object'});
    expect(body['tool_choice']['type'], 'tool');
    expect(body['tool_choice']['name'], 'chunk_draft');
    expect(result.value, {'title': 'x'});
    expect(result.rawText, '{"title":"x"}');
    expect(result.outputMode, StructuredOutputMode.toolCall);
    expect(result.finishReason, StructuredLlmFinishReason.stop);
  });

  test(
    'StructuredLlmProtocolAdapter caller supplies toolCall explicitly',
    () async {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'content': [
            {
              'type': 'tool_use',
              'name': 'chunk_draft',
              'input': {'title': 'interface'},
            },
          ],
          'stop_reason': 'tool_use',
        }, 200),
      );
      final StructuredLlmProtocolAdapter adapter = adapterFor(transport);

      final result = await adapter.completeStructured(
        profile: anthropicProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'return JSON')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.toolCall,
      );

      expect(transport.lastJsonBody['tool_choice']['name'], 'chunk_draft');
      expect(result.value, {'title': 'interface'});
      expect(result.outputMode, StructuredOutputMode.toolCall);
      expect(result.finishReason, StructuredLlmFinishReason.stop);
    },
  );

  test(
    'Anthropic text fallback is labeled textJson and maps stop_reason',
    () async {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'content': [
            {'type': 'text', 'text': '{"title":"fallback"}'},
          ],
          'stop_reason': 'end_turn',
        }, 200),
      );
      final adapter = adapterFor(transport);

      final result = await adapter.completeStructured(
        profile: anthropicProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'generate')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.toolCall,
      );

      expect(result.value, {'title': 'fallback'});
      expect(result.outputMode, StructuredOutputMode.textJson);
      expect(result.finishReason, StructuredLlmFinishReason.stop);
    },
  );

  test('Anthropic stop reasons map to safe structured metadata', () async {
    final cases = {
      'max_tokens': StructuredLlmFinishReason.length,
      'refusal': StructuredLlmFinishReason.contentFilter,
      'unrecognized': StructuredLlmFinishReason.unknown,
    };
    for (final entry in cases.entries) {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'content': [
            {
              'type': 'tool_use',
              'name': 'chunk_draft',
              'input': {'title': 'x'},
            },
          ],
          'stop_reason': entry.key,
        }, 200),
      );
      final adapter = adapterFor(transport);

      final result = await adapter.completeStructured(
        profile: anthropicProfile,
        apiKey: 'key',
        messages: const [LlmMessage(LlmRole.user, 'generate')],
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        mode: StructuredOutputMode.toolCall,
      );

      expect(result.finishReason, entry.value, reason: entry.key);
    }
  });

  test('extracts text deltas and ends on message_stop', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"A"}}\n\n'
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"B"}}\n\n'
        'event: message_stop\n'
        'data: {"type":"message_stop"}\n\n'
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"C"}}\n\n',
      ),
    );
    final adapter = adapterFor(transport);

    final text = await adapter
        .stream(profile: anthropicProfile, apiKey: 'k', messages: messages)
        .join();

    expect(text, 'AB');
  });

  test('assistant first receives one synthetic user turn', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n'
        'event: message_stop\n'
        'data: {"type":"message_stop"}\n\n',
      ),
    );
    final adapter = adapterFor(transport);

    await adapter
        .stream(
          profile: anthropicProfile,
          apiKey: 'k',
          messages: const [LlmMessage(LlmRole.assistant, 'hello')],
        )
        .drain<void>();

    expect(transport.lastOptions.data['messages'], [
      {'role': 'user', 'content': 'Begin the response as instructed above.'},
      {'role': 'assistant', 'content': 'hello'},
    ]);
  });

  test('trims and joins systems and merges adjacent visible roles', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n'
        'event: message_stop\n'
        'data: {"type":"message_stop"}\n\n',
      ),
    );
    final adapter = adapterFor(transport);
    final source = const [
      LlmMessage(LlmRole.system, '  rules  '),
      LlmMessage(LlmRole.system, '   '),
      LlmMessage(LlmRole.system, 'format'),
      LlmMessage(LlmRole.user, 'one'),
      LlmMessage(LlmRole.user, 'two'),
      LlmMessage(LlmRole.assistant, 'a'),
      LlmMessage(LlmRole.assistant, 'b'),
      LlmMessage(LlmRole.user, 'c'),
    ];

    await adapter
        .stream(
          profile: anthropicProfile.copyWith(maxOutputTokens: 8192),
          apiKey: 'k',
          messages: source,
        )
        .drain<void>();

    final request = transport.lastOptions;
    expect(request.data['system'], 'rules\n\nformat');
    expect(request.data['max_tokens'], 8192);
    expect(request.data['messages'], [
      {'role': 'user', 'content': 'one\n\ntwo'},
      {'role': 'assistant', 'content': 'a\n\nb'},
      {'role': 'user', 'content': 'c'},
    ]);
    for (final message in request.data['messages'] as List) {
      expect((message as Map).keys.toSet(), {'role', 'content'});
    }
    expect(source, hasLength(8));
  });

  test(
    'adds the synthetic user at most once for assistant-first history',
    () async {
      final transport = RecordingAdapter(
        (_) async => sseBody(
          'event: content_block_delta\n'
          'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n'
          'event: message_stop\n'
          'data: {"type":"message_stop"}\n\n',
        ),
      );
      final adapter = adapterFor(transport);

      await adapter
          .stream(
            profile: anthropicProfile,
            apiKey: 'k',
            messages: const [
              LlmMessage(LlmRole.assistant, 'a'),
              LlmMessage(LlmRole.assistant, 'b'),
              LlmMessage(LlmRole.user, 'c'),
            ],
          )
          .drain<void>();

      expect(transport.lastOptions.data['messages'], [
        {'role': 'user', 'content': 'Begin the response as instructed above.'},
        {'role': 'assistant', 'content': 'a\n\nb'},
        {'role': 'user', 'content': 'c'},
      ]);
    },
  );

  test('omits the system key when all system messages are empty', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}\n\n'
        'event: message_stop\n'
        'data: {"type":"message_stop"}\n\n',
      ),
    );
    final adapter = adapterFor(transport);

    await adapter
        .stream(
          profile: anthropicProfile,
          apiKey: 'k',
          messages: const [
            LlmMessage(LlmRole.system, '  '),
            LlmMessage(LlmRole.user, 'hello'),
          ],
        )
        .drain<void>();

    expect(transport.lastOptions.data.keys.toSet(), {
      'model',
      'max_tokens',
      'messages',
      'stream',
    });
  });

  test('ignores non-text and malformed frames before valid text', () async {
    final transport = RecordingAdapter(
      (_) async => sseBody(
        'event: ping\n'
        'data: {"type":"ping"}\n\n'
        'event: content_block_delta\n'
        'data: not-json\n\n'
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hidden"}}\n\n'
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":42}}\n\n'
        'event: message_delta\n'
        'data: {"type":"message_delta","delta":{"type":"text_delta","text":"ignored"}}\n\n'
        'event: unknown\n'
        'data: {"type":"unknown","text":"ignored"}\n\n'
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"good"}}\n\n'
        'event: message_stop\n'
        'data: {"type":"message_stop"}\n\n',
      ),
    );
    final adapter = adapterFor(transport);

    final text = await adapter
        .stream(profile: anthropicProfile, apiKey: 'k', messages: messages)
        .join();

    expect(text, 'good');
  });

  test('empty or stop-only streams are invalidResponse', () async {
    for (final body in [
      '',
      'event: message_stop\ndata: {"type":"message_stop"}\n\n',
    ]) {
      final adapter = adapterFor(RecordingAdapter((_) async => sseBody(body)));

      await expectLater(
        adapter
            .stream(profile: anthropicProfile, apiKey: 'k', messages: messages)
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

  test('complete joins text blocks and forwards the cancel token', () async {
    final token = CancelToken();
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'content': [
          {'type': 'thinking', 'thinking': 'hidden'},
          {'type': 'text', 'text': 'Hello'},
          {'type': 'tool_use', 'id': 'tool-1'},
          {'type': 'text', 'text': ' world'},
        ],
      }, 200),
    );
    final adapter = adapterFor(transport);

    final text = await adapter.complete(
      profile: anthropicProfile,
      apiKey: 'k',
      messages: messages,
      cancelToken: token,
    );

    final request = transport.lastOptions;
    expect(text, 'Hello world');
    expect(request.data.keys.toSet(), {
      'model',
      'max_tokens',
      'messages',
      'stream',
      'system',
    });
    expect(request.data['stream'], isFalse);
    expect(request.responseType, ResponseType.json);
    expect(request.cancelToken, same(token));
  });

  test(
    'complete rejects missing or non-text content as invalidResponse',
    () async {
      for (final response in [
        <String, Object?>{},
        {'content': <Object?>[]},
        {
          'content': [
            {'type': 'thinking', 'thinking': 'hidden'},
          ],
        },
        {
          'content': [
            {'type': 'text', 'text': ''},
          ],
        },
      ]) {
        final adapter = adapterFor(
          RecordingAdapter((_) async => jsonBody(response, 200)),
        );

        await expectLater(
          adapter.complete(
            profile: anthropicProfile,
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

  test('SSE error events become safe typed provider failures', () async {
    const apiKey = 'secret-key';
    const providerBody = 'provider response body';
    final cases = {
      'authentication_error': LlmFailureKind.unauthorized,
      'not_found_error': LlmFailureKind.modelOrEndpointNotFound,
      'rate_limit_error': LlmFailureKind.rateLimited,
      'overloaded_error': LlmFailureKind.server,
      'invalid_request_error': LlmFailureKind.invalidResponse,
    };

    for (final entry in cases.entries) {
      final transport = RecordingAdapter(
        (_) async => sseBody(
          'event: error\n'
          'data: {"type":"error","error":{"type":"${entry.key}","message":"$providerBody $apiKey"}}\n\n',
        ),
      );
      final adapter = adapterFor(transport);

      Object? failure;
      try {
        await adapter
            .stream(
              profile: anthropicProfile,
              apiKey: apiKey,
              messages: messages,
            )
            .drain<void>();
      } catch (error) {
        failure = error;
      }

      expect(failure, isA<LlmException>(), reason: entry.key);
      final exception = failure! as LlmException;
      expect(exception.kind, entry.value, reason: entry.key);
      expect(exception.toString(), isNot(contains(apiKey)));
      expect(exception.toString(), isNot(contains(providerBody)));
      expect(transport.requests, hasLength(1));
    }
  });

  test('generic 404 says the base URL or model may be wrong', () async {
    const apiKey = 'secret-key';
    const providerBody = 'provider response body';
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'error': {'message': '$providerBody $apiKey'},
      }, 404),
    );
    final adapter = adapterFor(transport);

    Object? failure;
    try {
      await adapter.complete(
        profile: anthropicProfile,
        apiKey: apiKey,
        messages: messages,
      );
    } catch (error) {
      failure = error;
    }

    expect(failure, isA<LlmException>());
    final exception = failure! as LlmException;
    expect(exception.kind, LlmFailureKind.modelOrEndpointNotFound);
    expect(exception.statusCode, 404);
    expect(exception.safeMessage, anyOf(contains('Base URL'), contains('模型')));
    expect(exception.toString(), isNot(contains(apiKey)));
    expect(exception.toString(), isNot(contains(providerBody)));
    expect(transport.requests, hasLength(1));
  });

  test('HTTP failures map to typed failures without retries', () async {
    final cases = {
      401: LlmFailureKind.unauthorized,
      404: LlmFailureKind.modelOrEndpointNotFound,
      429: LlmFailureKind.rateLimited,
      500: LlmFailureKind.server,
    };

    for (final entry in cases.entries) {
      final transport = RecordingAdapter(
        (_) async => jsonBody({
          'error': {'message': 'secret-key provider-body'},
        }, entry.key),
      );
      final adapter = adapterFor(transport);

      await expectLater(
        adapter.complete(
          profile: anthropicProfile,
          apiKey: 'secret-key',
          messages: messages,
        ),
        throwsA(
          isA<LlmException>()
              .having((error) => error.kind, 'kind', entry.value)
              .having((error) => error.statusCode, 'statusCode', entry.key),
        ),
      );
      expect(transport.requests, hasLength(1));
    }
  });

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
        adapter.complete(
          profile: anthropicProfile,
          apiKey: 'secret-key',
          messages: messages,
        ),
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
            profile: anthropicProfile,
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
        'event: content_block_delta\n'
        'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}\n\n'
        'event: message_stop\n'
        'data: {"type":"message_stop"}\n\n',
      ),
    );
    final adapter = adapterFor(transport);

    await adapter
        .stream(
          profile: anthropicProfile,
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
            'event: content_block_delta\n'
            'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"partial"}}\n\n',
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
            .stream(
              profile: anthropicProfile,
              apiKey: apiKey,
              messages: messages,
            )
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
