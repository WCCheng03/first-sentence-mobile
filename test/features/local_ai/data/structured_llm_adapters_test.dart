import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/anthropic_messages_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_json_object_parser.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_chat_completions_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/pinned_structured_llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/structured_llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

void main() {
  final schema = const LlmJsonSchema(name: 'test', schema: {'type': 'object'});

  group('LlmJsonObjectParser', () {
    test('parses plain and fenced JSON objects', () {
      const parser = LlmJsonObjectParser();
      expect(parser.parse('  {"title":"plain"}  '), {'title': 'plain'});
      expect(parser.parse('```json\n{"title":"fenced"}\n```'), {
        'title': 'fenced',
      });
    });
    test('extracts JSON after think blocks', () {
      const parser = LlmJsonObjectParser();
      expect(parser.parse('<think>Let me think.</think>{"title":"bare"}'), {
        'title': 'bare',
      });
      expect(
        parser.parse(
          '<think>Reasoning with {braces} and "quotes".</think>\n'
          '\n```json\n{"title":"fenced"}\n```',
        ),
        {'title': 'fenced'},
      );
      expect(
        parser.parse(
          '<think>First.</think><think>Second {"x":1}.</think>\n'
          '{"title":"plain"}',
        ),
        {'title': 'plain'},
      );
      expect(
        parser.parse('<THINK>case-insensitive</THINK>\n\n{"title":"upper"}'),
        {'title': 'upper'},
      );
    });
    test('extracts JSON embedded inside an unterminated think block', () {
      const parser = LlmJsonObjectParser();
      expect(
        parser.parse('<think>reasoning {"title":"inside"} still thinking'),
        {'title': 'inside'},
      );
      expect(parser.parse('<think>no json here</think>'), isNull);
      expect(parser.parse('<think>truncated without closing'), isNull);
    });

    test('still rejects prose-wrapped JSON without think tags', () {
      const parser = LlmJsonObjectParser();
      expect(parser.parse('Here is the result: {"title":"x"}'), isNull);
    });
    test('rejects arrays, scalars, truncated JSON and surrounding prose', () {
      const parser = LlmJsonObjectParser();
      for (final raw in [
        '[]',
        '"value"',
        '42',
        '{"title":',
        'Here is the result: {"title":"x"}',
      ]) {
        expect(parser.parse(raw), isNull, reason: raw);
      }
    });
  });

  test('structured result keeps raw text when JSON is invalid', () async {
    const raw = '{"title": "x",';
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'choices': [
          {
            'message': {'content': raw},
          },
        ],
      }, 200),
    );
    final adapter = OpenAiChatCompletionsAdapter(testDio(transport));

    final result = await adapter.completeStructured(
      profile: _openAiProfile,
      apiKey: 'key',
      messages: const [LlmMessage(LlmRole.user, 'generate')],
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
    );

    expect(result.value, isNull);
    expect(result.rawText, raw);
  });

  test('Anthropic falls back to text JSON when tool_use is absent', () async {
    const raw = '```json\n{"title":"fallback"}\n```';
    final transport = RecordingAdapter(
      (_) async => jsonBody({
        'content': [
          {'type': 'text', 'text': raw},
        ],
      }, 200),
    );
    final adapter = AnthropicMessagesAdapter(testDio(transport));

    final result = await adapter.completeStructured(
      profile: _anthropicProfile,
      apiKey: 'key',
      messages: const [LlmMessage(LlmRole.user, 'generate')],
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
    );

    expect(result.value, {'title': 'fallback'});
    expect(result.rawText, raw);
  });

  test(
    'structuredLlmClientProvider reads a typed client from llmClientProvider',
    () {
      final client = _StructuredFakeClient();
      final container = ProviderContainer(
        overrides: [llmClientProvider.overrideWithValue(client)],
      );
      addTearDown(container.dispose);

      expect(container.read(structuredLlmClientProvider), same(client));
    },
  );

  test('400 fallback emits primary then compatibility fallback', () async {
    final calls = <StructuredLlmCallKind>[];
    final adapter = _ObservingAdapter(
      structuredFailure: const LlmException(
        LlmFailureKind.invalidResponse,
        statusCode: 400,
      ),
      fallbackText: '{"title":"fallback"}',
    );
    final client = PinnedStructuredLlmClient(
      profile: _openAiProfile,
      apiKey: 'key',
      adapters: {_openAiProfile.protocol: adapter},
    );

    final result = await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'test')],
      schema: schema,
      onCall: calls.add,
    );

    expect(result.value, {'title': 'fallback'});
    expect(calls, [
      StructuredLlmCallKind.primary,
      StructuredLlmCallKind.jsonOnlyFallback,
    ]);
    expect(adapter.structuredCalls, 1);
    expect(adapter.completeCalls, 1);
  });

  test('422 fallback emits primary then compatibility fallback', () async {
    final calls = <StructuredLlmCallKind>[];
    final adapter = _ObservingAdapter(
      structuredFailure: const LlmException(
        LlmFailureKind.invalidResponse,
        statusCode: 422,
      ),
    );
    final client = PinnedStructuredLlmClient(
      profile: _openAiProfile,
      apiKey: 'key',
      adapters: {_openAiProfile.protocol: adapter},
    );

    await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'test')],
      schema: schema,
      onCall: calls.add,
    );

    expect(calls, [
      StructuredLlmCallKind.primary,
      StructuredLlmCallKind.jsonOnlyFallback,
    ]);
  });

  test('structured success emits only the primary call', () async {
    final calls = <StructuredLlmCallKind>[];
    final adapter = _ObservingAdapter();
    final client = PinnedStructuredLlmClient(
      profile: _openAiProfile,
      apiKey: 'key',
      adapters: {_openAiProfile.protocol: adapter},
    );

    await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'test')],
      schema: schema,
      onCall: calls.add,
    );

    expect(calls, [StructuredLlmCallKind.primary]);
    expect(adapter.structuredCalls, 1);
    expect(adapter.completeCalls, 0);
  });

  test('text-only primary emits only the primary call', () async {
    final calls = <StructuredLlmCallKind>[];
    final adapter = _TextOnlyAdapter('{"title":"primary"}');
    final client = PinnedStructuredLlmClient(
      profile: _openAiProfile,
      apiKey: 'key',
      adapters: {_openAiProfile.protocol: adapter},
    );

    final result = await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'test')],
      schema: schema,
      onCall: calls.add,
    );

    expect(result.value, {'title': 'primary'});
    expect(calls, [StructuredLlmCallKind.primary]);
    expect(adapter.completeCalls, 1);
  });
}

final _openAiProfile = LlmProfile(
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

final _anthropicProfile = LlmProfile(
  id: 'profile-2',
  spaceId: SpaceId.guest(),
  displayName: 'Anthropic',
  protocol: LlmProtocol.anthropicMessages,
  baseUrl: 'https://api.anthropic.com/v1',
  endpointPath: 'messages',
  modelId: 'claude-test',
  authHeaderName: 'x-api-key',
  authValueTemplate: '{{apiKey}}',
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

class _StructuredFakeClient implements LlmClient, StructuredLlmClient {
  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    Object? cancelToken,
  }) async => jsonEncode({'ok': true});

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    Object? cancelToken,
    StructuredLlmCallObserver? onCall,
  }) async =>
      const StructuredLlmResult(value: {'ok': true}, rawText: '{"ok":true}');

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    Object? cancelToken,
  }) => const Stream<String>.empty();
}

class _ObservingAdapter
    implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  _ObservingAdapter({
    this.structuredFailure,
    this.fallbackText = '{"title":"fallback"}',
  });

  final LlmException? structuredFailure;
  final String fallbackText;
  int structuredCalls = 0;
  int completeCalls = 0;

  @override
  Future<StructuredLlmResult> completeStructured({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
  }) async {
    structuredCalls++;
    final failure = structuredFailure;
    if (failure != null) {
      throw failure;
    }
    return const StructuredLlmResult(
      value: {'title': 'structured'},
      rawText: '{"title":"structured"}',
    );
  }

  @override
  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    completeCalls++;
    return fallbackText;
  }

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) => const Stream<String>.empty();
}

class _TextOnlyAdapter implements LlmProtocolAdapter {
  _TextOnlyAdapter(this.text);

  final String text;
  int completeCalls = 0;

  @override
  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    completeCalls++;
    return text;
  }

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) => const Stream<String>.empty();
}
