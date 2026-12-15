import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/anthropic_messages_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_chat_completions_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_responses_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/pinned_structured_llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/structured_llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import '../../../support/fakes.dart';
import '../../../support/local_ai_fakes.dart';

void main() {
  final schema = const LlmJsonSchema(name: 'test', schema: {'type': 'object'});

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
      mode: StructuredOutputMode.jsonSchema,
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
      mode: StructuredOutputMode.toolCall,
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
    expect(adapter.lastStructuredMode, StructuredOutputMode.jsonSchema);
  });

  test('OpenAI Responses uses the jsonSchema native structured mode', () async {
    final adapter = _ObservingAdapter();
    final client = PinnedStructuredLlmClient(
      profile: _responsesProfile,
      apiKey: 'key',
      adapters: {_responsesProfile.protocol: adapter},
    );
    final calls = <StructuredLlmCallKind>[];
    await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'test')],
      schema: schema,
      onCall: calls.add,
    );
    expect(calls, [StructuredLlmCallKind.primary]);
    expect(adapter.lastStructuredMode, StructuredOutputMode.jsonSchema);
  });

  test('llmProtocolAdaptersProvider registers the Responses adapter', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(
      container.read(llmProtocolAdaptersProvider)[LlmProtocol.openAiResponses],
      isA<OpenAiResponsesAdapter>(),
    );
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

final _responsesProfile = LlmProfile(
  id: 'profile-3',
  spaceId: SpaceId.guest(),
  displayName: 'OpenAI Responses',
  protocol: LlmProtocol.openAiResponses,
  baseUrl: 'https://api.openai.com/v1',
  endpointPath: 'responses',
  modelId: 'gpt-responses',
  authHeaderName: 'Authorization',
  authValueTemplate: 'Bearer {{apiKey}}',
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
    StructuredOutputModeCache? modeCache,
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
  StructuredOutputMode? lastStructuredMode;

  @override
  Future<StructuredLlmResult> completeStructured({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    required StructuredOutputMode mode,
    CancelToken? cancelToken,
  }) async {
    structuredCalls++;
    lastStructuredMode = mode;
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
