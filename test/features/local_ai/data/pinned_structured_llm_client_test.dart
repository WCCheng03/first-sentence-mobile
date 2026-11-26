import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/pinned_structured_llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/structured_llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

void main() {
  final profile = LlmProfile(
    id: 'profile-1',
    spaceId: SpaceId.guest(),
    displayName: '测试模型',
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'http://127.0.0.1:8080',
    endpointPath: '/v1/chat/completions',
    modelId: 'test-model',
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
    createdAt: DateTime.utc(2026, 10, 28),
    updatedAt: DateTime.utc(2026, 10, 28),
  );

  test(
    'uses the pinned profile and api key without repository lookup',
    () async {
      final adapter = _FakeAdapter();
      final client = PinnedStructuredLlmClient(
        profile: profile,
        apiKey: 'secret',
        adapters: {profile.protocol: adapter},
      );

      await client.completeStructured(
        space: SpaceId.guest(),
        messages: const [LlmMessage(LlmRole.user, 'hello')],
        schema: const LlmJsonSchema(name: 'test', schema: {'type': 'object'}),
      );

      expect(adapter.profile?.modelId, 'test-model');
      expect(adapter.apiKey, 'secret');
      expect(adapter.structuredMode, StructuredOutputMode.jsonSchema);
    },
  );

  test('falls back to JSON-only on unsupported structured responses', () async {
    final adapter = _FakeAdapter(
      structuredError: const LlmException(
        LlmFailureKind.invalidResponse,
        statusCode: 400,
      ),
      fallbackText: '{"title":"fallback"}',
    );
    final client = PinnedStructuredLlmClient(
      profile: profile,
      apiKey: null,
      adapters: {profile.protocol: adapter},
    );

    final result = await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'hello')],
      schema: const LlmJsonSchema(name: 'test', schema: {'type': 'object'}),
    );

    expect(result.value, {'title': 'fallback'});
    expect(adapter.completeCalls, 1);
    expect(adapter.lastCompleteMessages.last.content, contains('JSON object'));
  });

  test('does not fallback on non-400 failures', () async {
    final adapter = _FakeAdapter(
      structuredError: const LlmException(LlmFailureKind.unauthorized),
    );
    final client = PinnedStructuredLlmClient(
      profile: profile,
      apiKey: 'secret',
      adapters: {profile.protocol: adapter},
    );

    await expectLater(
      client.completeStructured(
        space: SpaceId.guest(),
        messages: const [LlmMessage(LlmRole.user, 'hello')],
        schema: const LlmJsonSchema(name: 'test', schema: {'type': 'object'}),
      ),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.unauthorized,
        ),
      ),
    );
    expect(adapter.completeCalls, 0);
  });

  test('Anthropic ladder advances from toolCall to text JSON', () async {
    final anthropicProfile = LlmProfile(
      id: 'anthropic-profile',
      spaceId: SpaceId.guest(),
      displayName: 'Anthropic',
      protocol: LlmProtocol.anthropicMessages,
      baseUrl: 'https://api.anthropic.com/v1',
      endpointPath: 'messages',
      modelId: 'claude-test',
      authHeaderName: 'x-api-key',
      authValueTemplate: '{{apiKey}}',
      createdAt: DateTime.utc(2026, 10, 28),
      updatedAt: DateTime.utc(2026, 10, 28),
    );
    final adapter = _LadderFakeAdapter(
      failures: {
        StructuredOutputMode.toolCall: const LlmException(
          LlmFailureKind.invalidResponse,
          statusCode: 400,
        ),
      },
      fallbackText: 'note {"title":"from-text","ok":true}',
    );
    final client = PinnedStructuredLlmClient(
      profile: anthropicProfile,
      apiKey: 'secret',
      adapters: {anthropicProfile.protocol: adapter},
    );
    const schema = LlmJsonSchema(
      name: 'review',
      schema: {
        'type': 'object',
        'properties': {
          'title': {'type': 'string'},
          'ok': {'type': 'boolean'},
        },
      },
    );
    final cache = StructuredOutputModeCache();
    final calls = <StructuredLlmCallKind>[];

    final result = await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'hello')],
      schema: schema,
      modeCache: cache,
      onCall: calls.add,
    );

    expect(result.value, {'title': 'from-text', 'ok': true});
    expect(adapter.attemptedModes, [StructuredOutputMode.toolCall]);
    expect(adapter.completeCalls, 1);
    expect(calls, [
      StructuredLlmCallKind.primary,
      StructuredLlmCallKind.jsonOnlyFallback,
    ]);
    expect(cache.modeFor(schema.name), StructuredOutputMode.textJson);
  });

  test('cached OpenAI mode starts at that mode', () async {
    final adapter = _LadderFakeAdapter();
    final client = PinnedStructuredLlmClient(
      profile: profile,
      apiKey: 'secret',
      adapters: {profile.protocol: adapter},
    );
    const schema = LlmJsonSchema(name: 'core', schema: {'type': 'object'});
    final cache = StructuredOutputModeCache()
      ..remember(schema.name, StructuredOutputMode.jsonObject);

    await client.completeStructured(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'hello')],
      schema: schema,
      modeCache: cache,
    );

    expect(adapter.attemptedModes, [StructuredOutputMode.jsonObject]);
    expect(cache.modeFor(schema.name), StructuredOutputMode.jsonObject);
  });

  test('parallel calls probe an unsupported mode only once', () async {
    final adapter = _LadderFakeAdapter(
      failures: {
        StructuredOutputMode.jsonSchema: const LlmException(
          LlmFailureKind.invalidResponse,
          statusCode: 400,
        ),
      },
    );
    final client = PinnedStructuredLlmClient(
      profile: profile,
      apiKey: 'secret',
      adapters: {profile.protocol: adapter},
    );
    const schema = LlmJsonSchema(name: 'core', schema: {'type': 'object'});
    final cache = StructuredOutputModeCache();

    await Future.wait([
      client.completeStructured(
        space: SpaceId.guest(),
        messages: const [LlmMessage(LlmRole.user, 'first')],
        schema: schema,
        modeCache: cache,
      ),
      client.completeStructured(
        space: SpaceId.guest(),
        messages: const [LlmMessage(LlmRole.user, 'second')],
        schema: schema,
        modeCache: cache,
      ),
    ]);

    expect(
      adapter.attemptedModes.where(
        (mode) => mode == StructuredOutputMode.jsonSchema,
      ),
      hasLength(1),
    );
    expect(
      adapter.attemptedModes.where(
        (mode) => mode == StructuredOutputMode.toolCall,
      ),
      hasLength(2),
    );
    expect(cache.modeFor(schema.name), StructuredOutputMode.toolCall);
  });
}

class _FakeAdapter implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  _FakeAdapter({this.structuredError, this.fallbackText = '{}'});

  final LlmException? structuredError;
  final String fallbackText;
  LlmProfile? profile;
  String? apiKey;
  StructuredOutputMode? structuredMode;
  int completeCalls = 0;
  List<LlmMessage> lastCompleteMessages = const [];

  @override
  Future<StructuredLlmResult> completeStructured({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    required StructuredOutputMode mode,
    CancelToken? cancelToken,
  }) async {
    this.profile = profile;
    this.apiKey = apiKey;
    structuredMode = mode;
    final error = structuredError;
    if (error != null) {
      throw error;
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
    this.profile = profile;
    this.apiKey = apiKey;
    completeCalls++;
    lastCompleteMessages = messages;
    return fallbackText;
  }

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) => const Stream.empty();
}

class _LadderFakeAdapter
    implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  _LadderFakeAdapter({
    this.failures = const {},
    this.fallbackText = '{"title":"fallback"}',
  });

  final Map<StructuredOutputMode, LlmException> failures;
  final String fallbackText;
  final List<StructuredOutputMode> attemptedModes = [];
  int completeCalls = 0;

  @override
  Future<StructuredLlmResult> completeStructured({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    required StructuredOutputMode mode,
    CancelToken? cancelToken,
  }) async {
    attemptedModes.add(mode);
    final failure = failures[mode];
    if (failure != null) {
      throw failure;
    }
    return StructuredLlmResult(
      value: {'title': 'structured'},
      rawText: '{"title":"structured"}',
      outputMode: mode,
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
