import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/structured_llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import '../../../support/local_ai_fakes.dart';

const messages = [
  LlmMessage(LlmRole.system, 'Be concise.'),
  LlmMessage(LlmRole.user, 'Hello'),
];

void main() {
  final space = SpaceId.guest();
  late app_db.AppDatabase db;
  late LlmProviderRepository repo;
  late LlmProviderKeyStore keyStore;
  late RecordingProtocolAdapter openAi;
  late RecordingProtocolAdapter anthropic;
  late RecordingProtocolAdapter responses;
  late DefaultLlmClient client;

  setUp(() {
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    repo = LlmProviderRepository(db, now: () => DateTime.utc(2026, 10, 24, 12));
    keyStore = LlmProviderKeyStore(MemorySecureValueStore());
    openAi = RecordingProtocolAdapter(
      streamText: 'openai',
      completeText: 'openai-complete',
    );
    anthropic = RecordingProtocolAdapter(
      streamText: 'anthropic',
      completeText: 'anthropic-complete',
    );
    responses = RecordingProtocolAdapter(
      streamText: 'responses',
      completeText: 'responses-complete',
    );
    client = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.openAiChatCompletions: openAi,
      LlmProtocol.anthropicMessages: anthropic,
      LlmProtocol.openAiResponses: responses,
    });
  });

  tearDown(() => db.close());

  test(
    'routes to the active protocol and switches on the next request',
    () async {
      final first = await repo.createProfile(
        space,
        _input(protocol: LlmProtocol.openAiChatCompletions),
      );
      await keyStore.write(space, first.id, 'openai-key');

      expect(
        await client.streamReply(space: space, messages: messages).join(),
        'openai',
      );

      final second = await repo.createProfile(
        space,
        _input(name: 'Anthropic', protocol: LlmProtocol.anthropicMessages),
      );
      await keyStore.write(space, second.id, 'anthropic-key');
      await repo.setActiveProfile(space, second.id);

      expect(
        await client.streamReply(space: space, messages: messages).join(),
        'anthropic',
      );
      expect(openAi.streamCalls, 1);
      expect(anthropic.streamCalls, 1);
      expect(anthropic.lastApiKey, 'anthropic-key');
    },
  );

  test(
    'in-flight request keeps its profile when active profile changes',
    () async {
      final first = await repo.createProfile(
        space,
        _input(protocol: LlmProtocol.openAiChatCompletions),
      );
      await keyStore.write(space, first.id, 'openai-key');
      final second = await repo.createProfile(
        space,
        _input(name: 'Anthropic', protocol: LlmProtocol.anthropicMessages),
      );
      await keyStore.write(space, second.id, 'anthropic-key');

      openAi.streamGate = Completer<void>();
      final firstReply = client
          .streamReply(space: space, messages: messages)
          .toList();
      await openAi.streamStarted.future;

      await repo.setActiveProfile(space, second.id);
      openAi.streamGate!.complete();

      expect(await firstReply, ['openai']);
      expect(openAi.lastProfile?.id, first.id);
      expect(openAi.lastApiKey, 'openai-key');
      expect(
        await client.streamReply(space: space, messages: messages).join(),
        'anthropic',
      );
      expect(anthropic.lastProfile?.id, second.id);
      expect(anthropic.lastApiKey, 'anthropic-key');
    },
  );

  test('missing active profile is a configuration error', () async {
    await expectLater(
      client.streamReply(space: space, messages: messages).drain<void>(),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.configuration,
        ),
      ),
    );

    await expectLater(
      client.completeReply(space: space, messages: messages),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.configuration,
        ),
      ),
    );
    expect(openAi.streamCalls, 0);
    expect(openAi.completeCalls, 0);
  });

  test('key is read for each request and never placed in messages', () async {
    final profile = await repo.createProfile(space, _input(name: 'One'));
    await keyStore.write(space, profile.id, 'secret');

    await client.streamReply(space: space, messages: messages).drain<void>();

    expect(openAi.lastApiKey, 'secret');
    expect(openAi.lastMessages, same(messages));
    expect(
      openAi.lastMessages!.every(
        (message) => !message.content.contains('secret'),
      ),
      isTrue,
    );

    await keyStore.write(space, profile.id, 'replacement');
    await client.completeReply(space: space, messages: messages);
    expect(openAi.completeCalls, 1);
    expect(openAi.lastApiKey, 'replacement');
  });

  test('unknown protocol is a configuration error with no fallback', () async {
    await repo.createProfile(
      space,
      _input(protocol: LlmProtocol.openAiChatCompletions),
    );
    final noOpenAi = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.anthropicMessages: anthropic,
    });

    await expectLater(
      noOpenAi.completeReply(space: space, messages: messages),
      throwsA(
        isA<LlmException>().having(
          (error) => error.kind,
          'kind',
          LlmFailureKind.configuration,
        ),
      ),
    );
    expect(anthropic.completeCalls, 0);
  });

  test(
    'adapter lookup cannot be changed through the constructor map',
    () async {
      final adapters = <LlmProtocol, LlmProtocolAdapter>{
        LlmProtocol.openAiChatCompletions: openAi,
      };
      final stableClient = DefaultLlmClient(repo, keyStore, adapters);
      adapters[LlmProtocol.openAiChatCompletions] = anthropic;
      await repo.createProfile(
        space,
        _input(protocol: LlmProtocol.openAiChatCompletions),
      );

      expect(
        await stableClient.streamReply(space: space, messages: messages).join(),
        'openai',
      );
      expect(openAi.streamCalls, 1);
      expect(anthropic.streamCalls, 0);
    },
  );

  test('stream and complete preserve the caller cancel token', () async {
    await repo.createProfile(space, _input());
    final streamToken = CancelToken();
    final completeToken = CancelToken();

    await client
        .streamReply(space: space, messages: messages, cancelToken: streamToken)
        .drain<void>();
    await client.completeReply(
      space: space,
      messages: messages,
      cancelToken: completeToken,
    );

    expect(openAi.lastStreamCancelToken, same(streamToken));
    expect(openAi.lastCompleteCancelToken, same(completeToken));
    expect(openAi.lastCompleteResult, 'openai-complete');
  });

  test('existing completeReply still returns text', () async {
    await repo.createProfile(space, _input());

    expect(
      await client.completeReply(space: space, messages: messages),
      'openai-complete',
    );
  });

  test('client falls back to JSON-only completion on 400', () async {
    await repo.createProfile(space, _input());
    await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');
    final unsupportedStructuredAdapter = FailingStructuredAdapter(
      statusCode: 400,
    );
    final fallbackClient = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.openAiChatCompletions: unsupportedStructuredAdapter,
    });
    final calls = <StructuredLlmCallKind>[];

    final result = await fallbackClient.completeStructured(
      space: space,
      messages: messages,
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
      onCall: calls.add,
    );

    expect(result.value, isA<Map>());
    expect(calls, [
      StructuredLlmCallKind.primary,
      StructuredLlmCallKind.jsonOnlyFallback,
    ]);
    expect(unsupportedStructuredAdapter.completeCalls, 1);
    expect(unsupportedStructuredAdapter.structuredCalls, 1);
    expect(
      unsupportedStructuredAdapter.lastStructuredMode,
      StructuredOutputMode.jsonSchema,
    );
    expect(
      unsupportedStructuredAdapter.lastCompleteMessages!.last.role,
      LlmRole.system,
    );
    expect(
      unsupportedStructuredAdapter.lastCompleteMessages!.last.content,
      contains('JSON'),
    );
  });

  test(
    'client does not fall back for auth, rate, server or network errors',
    () async {
      await repo.createProfile(space, _input());
      await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');

      for (final failure in [
        const LlmException(LlmFailureKind.unauthorized, statusCode: 401),
        const LlmException(LlmFailureKind.rateLimited, statusCode: 429),
        const LlmException(LlmFailureKind.server, statusCode: 500),
        const LlmException(LlmFailureKind.network),
      ]) {
        final adapter = FailingStructuredAdapter(failure: failure);
        final fallbackClient = DefaultLlmClient(repo, keyStore, {
          LlmProtocol.openAiChatCompletions: adapter,
        });
        final calls = <StructuredLlmCallKind>[];

        await expectLater(
          fallbackClient.completeStructured(
            space: space,
            messages: messages,
            schema: const LlmJsonSchema(
              name: 'chunk_draft',
              schema: {'type': 'object'},
            ),
            onCall: calls.add,
          ),
          throwsA(same(failure)),
        );
        expect(calls, [StructuredLlmCallKind.primary]);
        expect(adapter.structuredCalls, 1);
        expect(adapter.completeCalls, 0);
      }
    },
  );

  test('client emits one primary call for a text-only JSON prompt', () async {
    await repo.createProfile(space, _input());
    await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');
    final calls = <StructuredLlmCallKind>[];

    await client.completeStructured(
      space: space,
      messages: messages,
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
      onCall: calls.add,
    );

    expect(calls, [StructuredLlmCallKind.primary]);
    expect(openAi.completeCalls, 1);
  });

  test(
    'client uses the OpenAI Responses ladder for structured calls',
    () async {
      final adapter = LadderStructuredAdapter(
        failures: {
          StructuredOutputMode.jsonSchema: const LlmException(
            LlmFailureKind.invalidResponse,
            statusCode: 400,
          ),
          StructuredOutputMode.toolCall: const LlmException(
            LlmFailureKind.invalidResponse,
            statusCode: 400,
          ),
          StructuredOutputMode.jsonObject: const LlmException(
            LlmFailureKind.invalidResponse,
            statusCode: 422,
          ),
        },
      );
      final responsesClient = DefaultLlmClient(repo, keyStore, {
        LlmProtocol.openAiResponses: adapter,
      });
      final profile = await repo.createProfile(
        space,
        _input(name: 'Responses', protocol: LlmProtocol.openAiResponses),
      );
      await keyStore.write(space, profile.id, 'key');
      await repo.setActiveProfile(space, profile.id);
      final calls = <StructuredLlmCallKind>[];

      final result = await responsesClient.completeStructured(
        space: space,
        messages: messages,
        schema: const LlmJsonSchema(
          name: 'chunk_draft',
          schema: {'type': 'object'},
        ),
        modeCache: StructuredOutputModeCache(),
        onCall: calls.add,
      );

      expect(result.value, {'title': 'fallback'});
      expect(adapter.attemptedModes, [
        StructuredOutputMode.jsonSchema,
        StructuredOutputMode.toolCall,
        StructuredOutputMode.jsonObject,
      ]);
      expect(adapter.completeCalls, 1);
      expect(calls, [
        StructuredLlmCallKind.primary,
        StructuredLlmCallKind.toolCallFallback,
        StructuredLlmCallKind.jsonObjectFallback,
        StructuredLlmCallKind.jsonOnlyFallback,
      ]);
    },
  );

  test('routes a Responses profile to its adapter', () async {
    await repo.createProfile(
      space,
      _input(name: 'Responses', protocol: LlmProtocol.openAiResponses),
    );

    expect(
      await client.streamReply(space: space, messages: messages).join(),
      'responses',
    );
    expect(
      await client.completeReply(space: space, messages: messages),
      'responses-complete',
    );
    expect(responses.streamCalls, 1);
    expect(responses.completeCalls, 1);
    expect(openAi.streamCalls, 0);
    expect(openAi.completeCalls, 0);
  });

  test('client selects toolCall for Anthropic structured calls', () async {
    final anthropicStructured = FailingStructuredAdapter();
    final anthropicClient = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.anthropicMessages: anthropicStructured,
    });
    final profile = await repo.createProfile(
      space,
      _input(name: 'Anthropic', protocol: LlmProtocol.anthropicMessages),
    );
    await keyStore.write(space, profile.id, 'key');
    await repo.setActiveProfile(space, profile.id);

    await anthropicClient.completeStructured(
      space: space,
      messages: messages,
      schema: const LlmJsonSchema(
        name: 'chunk_draft',
        schema: {'type': 'object'},
      ),
    );

    expect(
      anthropicStructured.lastStructuredMode,
      StructuredOutputMode.toolCall,
    );
  });

  test('400 fallback is remembered for later calls in the same task', () async {
    await repo.createProfile(space, _input());
    await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');
    final adapter = LadderStructuredAdapter(
      failures: {
        StructuredOutputMode.jsonSchema: const LlmException(
          LlmFailureKind.invalidResponse,
          statusCode: 400,
        ),
      },
    );
    final ladderClient = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.openAiChatCompletions: adapter,
    });
    const schema = LlmJsonSchema(
      name: 'chunk_draft',
      schema: {
        'type': 'object',
        'properties': {
          'title': {'type': 'string'},
        },
      },
    );
    final cache = StructuredOutputModeCache();
    final firstCalls = <StructuredLlmCallKind>[];
    final secondCalls = <StructuredLlmCallKind>[];

    await ladderClient.completeStructured(
      space: space,
      messages: messages,
      schema: schema,
      modeCache: cache,
      onCall: firstCalls.add,
    );
    await ladderClient.completeStructured(
      space: space,
      messages: messages,
      schema: schema,
      modeCache: cache,
      onCall: secondCalls.add,
    );

    expect(cache.modeFor(schema.name), StructuredOutputMode.toolCall);
    expect(adapter.attemptedModes, [
      StructuredOutputMode.jsonSchema,
      StructuredOutputMode.toolCall,
      StructuredOutputMode.toolCall,
    ]);
    expect(firstCalls, [
      StructuredLlmCallKind.primary,
      StructuredLlmCallKind.toolCallFallback,
    ]);
    expect(secondCalls, [StructuredLlmCallKind.primary]);
  });

  test('422 advances exactly one mode and caches that mode', () async {
    await repo.createProfile(space, _input());
    await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');
    final adapter = LadderStructuredAdapter(
      failures: {
        StructuredOutputMode.jsonSchema: const LlmException(
          LlmFailureKind.invalidResponse,
          statusCode: 422,
        ),
      },
    );
    final ladderClient = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.openAiChatCompletions: adapter,
    });
    const schema = LlmJsonSchema(
      name: 'chunk_draft',
      schema: {'type': 'object'},
    );
    final cache = StructuredOutputModeCache();

    await ladderClient.completeStructured(
      space: space,
      messages: messages,
      schema: schema,
      modeCache: cache,
    );

    expect(adapter.attemptedModes, [
      StructuredOutputMode.jsonSchema,
      StructuredOutputMode.toolCall,
    ]);
    expect(cache.modeFor(schema.name), StructuredOutputMode.toolCall);
  });

  test('OpenAI ladder reaches text JSON with schema root keys', () async {
    await repo.createProfile(space, _input());
    await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');
    final adapter = LadderStructuredAdapter(
      failures: {
        StructuredOutputMode.jsonSchema: const LlmException(
          LlmFailureKind.invalidResponse,
          statusCode: 400,
        ),
        StructuredOutputMode.toolCall: const LlmException(
          LlmFailureKind.invalidResponse,
          statusCode: 400,
        ),
        StructuredOutputMode.jsonObject: const LlmException(
          LlmFailureKind.invalidResponse,
          statusCode: 422,
        ),
      },
      fallbackText: 'chatter {"title":"decoy"} {"title":"chosen","ok":true}',
    );
    final ladderClient = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.openAiChatCompletions: adapter,
    });
    const schema = LlmJsonSchema(
      name: 'chunk_draft',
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

    final result = await ladderClient.completeStructured(
      space: space,
      messages: messages,
      schema: schema,
      modeCache: cache,
      onCall: calls.add,
    );

    expect(result.value, {'title': 'chosen', 'ok': true});
    expect(adapter.attemptedModes, [
      StructuredOutputMode.jsonSchema,
      StructuredOutputMode.toolCall,
      StructuredOutputMode.jsonObject,
    ]);
    expect(adapter.completeCalls, 1);
    expect(calls, [
      StructuredLlmCallKind.primary,
      StructuredLlmCallKind.toolCallFallback,
      StructuredLlmCallKind.jsonObjectFallback,
      StructuredLlmCallKind.jsonOnlyFallback,
    ]);
    expect(cache.modeFor(schema.name), StructuredOutputMode.textJson);
  });

  test('cached textJson starts at the text-only path', () async {
    await repo.createProfile(space, _input());
    await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');
    final adapter = LadderStructuredAdapter(fallbackText: '{"title":"cached"}');
    final ladderClient = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.openAiChatCompletions: adapter,
    });
    const schema = LlmJsonSchema(
      name: 'chunk_draft',
      schema: {'type': 'object'},
    );
    final cache = StructuredOutputModeCache()
      ..remember(schema.name, StructuredOutputMode.textJson);
    final calls = <StructuredLlmCallKind>[];

    final result = await ladderClient.completeStructured(
      space: space,
      messages: messages,
      schema: schema,
      modeCache: cache,
      onCall: calls.add,
    );

    expect(result.value, {'title': 'cached'});
    expect(adapter.attemptedModes, isEmpty);
    expect(adapter.completeCalls, 1);
    expect(calls, [StructuredLlmCallKind.primary]);
  });

  test('non-compatibility failures never advance the mode ladder', () async {
    await repo.createProfile(space, _input());
    await keyStore.write(space, (await repo.activeProfile(space))!.id, 'key');
    const schema = LlmJsonSchema(
      name: 'chunk_draft',
      schema: {'type': 'object'},
    );

    for (final failure in [
      const LlmException(LlmFailureKind.unauthorized, statusCode: 401),
      const LlmException(
        LlmFailureKind.modelOrEndpointNotFound,
        statusCode: 404,
      ),
      const LlmException(LlmFailureKind.rateLimited, statusCode: 429),
      const LlmException(LlmFailureKind.server, statusCode: 500),
      const LlmException(LlmFailureKind.network),
      const LlmException(LlmFailureKind.cancelled),
    ]) {
      final adapter = LadderStructuredAdapter(
        failures: {StructuredOutputMode.jsonSchema: failure},
      );
      final ladderClient = DefaultLlmClient(repo, keyStore, {
        LlmProtocol.openAiChatCompletions: adapter,
      });
      final cache = StructuredOutputModeCache();

      await expectLater(
        ladderClient.completeStructured(
          space: space,
          messages: messages,
          schema: schema,
          modeCache: cache,
        ),
        throwsA(same(failure)),
      );
      expect(adapter.attemptedModes, [StructuredOutputMode.jsonSchema]);
      expect(adapter.completeCalls, 0);
      expect(cache.modeFor(schema.name), isNull);
    }
  });

  test('mode cache round-trips through JSON', () {
    final cache = StructuredOutputModeCache()
      ..remember('core', StructuredOutputMode.toolCall)
      ..remember('review', StructuredOutputMode.textJson);

    final encoded = cache.toJson();
    expect(encoded, {'core': 'toolCall', 'review': 'textJson'});

    final restored = StructuredOutputModeCache.fromJson(encoded);
    expect(restored.modeFor('core'), StructuredOutputMode.toolCall);
    expect(restored.modeFor('review'), StructuredOutputMode.textJson);
    expect(
      StructuredOutputModeCache.fromJson(const {'core': 'unknown'})
          .modeFor('core'),
      isNull,
    );
  });
}

class RecordingProtocolAdapter implements LlmProtocolAdapter {
  RecordingProtocolAdapter({
    required this.streamText,
    required this.completeText,
  });

  final String streamText;
  final String completeText;
  Completer<void>? streamGate;
  final Completer<void> streamStarted = Completer<void>();

  int streamCalls = 0;
  int completeCalls = 0;
  LlmProfile? lastProfile;
  String? lastApiKey;
  List<LlmMessage>? lastMessages;
  CancelToken? lastStreamCancelToken;
  CancelToken? lastCompleteCancelToken;
  String? lastCompleteResult;

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    streamCalls++;
    lastProfile = profile;
    lastApiKey = apiKey;
    lastMessages = messages;
    lastStreamCancelToken = cancelToken;
    if (!streamStarted.isCompleted) {
      streamStarted.complete();
    }
    final gate = streamGate;
    if (gate != null) {
      await gate.future;
    }
    yield streamText;
  }

  @override
  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    completeCalls++;
    lastProfile = profile;
    lastApiKey = apiKey;
    lastMessages = messages;
    lastCompleteCancelToken = cancelToken;
    lastCompleteResult = completeText;
    return completeText;
  }
}

class FailingStructuredAdapter
    implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  FailingStructuredAdapter({
    this.failure = const LlmException(
      LlmFailureKind.invalidResponse,
      statusCode: 400,
    ),
    this.statusCode,
  });

  final LlmException failure;
  final int? statusCode;
  int structuredCalls = 0;
  int completeCalls = 0;
  List<LlmMessage>? lastCompleteMessages;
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
    throw statusCode == null
        ? failure
        : LlmException(failure.kind, statusCode: statusCode);
  }

  @override
  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    completeCalls++;
    lastCompleteMessages = messages;
    return '{"title":"fallback"}';
  }

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) => const Stream<String>.empty();
}

/// Records every attempted structured mode and fails only selected modes.
class LadderStructuredAdapter
    implements LlmProtocolAdapter, StructuredLlmProtocolAdapter {
  LadderStructuredAdapter({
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

LlmProfileInput _input({
  String name = 'OpenAI',
  LlmProtocol protocol = LlmProtocol.openAiChatCompletions,
}) {
  final anthropic = protocol == LlmProtocol.anthropicMessages;
  final responses = protocol == LlmProtocol.openAiResponses;
  return LlmProfileInput(
    displayName: name,
    protocol: protocol,
    baseUrl: anthropic
        ? 'https://api.anthropic.com/v1'
        : 'https://api.openai.com/v1',
    endpointPath: anthropic
        ? 'messages'
        : responses
        ? 'responses'
        : 'chat/completions',
    modelId: anthropic
        ? 'claude-test'
        : responses
        ? 'gpt-responses'
        : 'gpt-test',
    authHeaderName: anthropic ? 'x-api-key' : 'Authorization',
    authValueTemplate: anthropic ? '{{apiKey}}' : 'Bearer {{apiKey}}',
  );
}
