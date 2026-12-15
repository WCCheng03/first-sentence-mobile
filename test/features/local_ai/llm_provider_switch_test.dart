import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/data/anthropic_messages_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_chat_completions_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_responses_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../support/local_ai_fakes.dart';

const _openAiUri = 'https://openai.test/v1/chat/completions';
const _anthropicUri = 'https://anthropic.test/v1/messages';
const _responsesUri = 'https://responses.test/v1/responses';

const _messages = [
  LlmMessage(LlmRole.system, 'Be concise.'),
  LlmMessage(LlmRole.user, 'Hello'),
];

/// Answers each protocol on its own wire endpoint.
///
/// The next request can be held open, so the test can prove that switching the
/// active profile never rewrites a request that is already on the wire.
class SwitchingWire {
  SwitchingWire() {
    transport = RecordingAdapter(_fetch);
  }

  Completer<void>? _releaseNextRequest;
  final Completer<void> _firstRequestSeen = Completer<void>();
  late final RecordingAdapter transport;

  /// Every URI the client actually asked for, in order.
  List<String> get requestedUris => [
    for (final request in transport.requests) request.uri.toString(),
  ];

  RequestOptions get lastRequest => transport.requests.last;

  Future<void> get firstRequestSeen => _firstRequestSeen.future;

  /// Holds the next request open until the returned completer is completed.
  Completer<void> holdNextRequest() {
    final completer = Completer<void>();
    _releaseNextRequest = completer;
    return completer;
  }

  Future<ResponseBody> _fetch(RequestOptions options) async {
    if (!_firstRequestSeen.isCompleted) {
      _firstRequestSeen.complete();
    }
    final release = _releaseNextRequest;
    if (release != null) {
      _releaseNextRequest = null;
      await release.future;
    }
    final uri = options.uri.toString();
    if (uri == _anthropicUri) {
      return options.responseType == ResponseType.stream
          ? _anthropicStreamBody()
          : _anthropicCompleteBody();
    }
    if (uri == _responsesUri) {
      return options.responseType == ResponseType.stream
          ? _responsesStreamBody()
          : _responsesCompleteBody();
    }
    return options.responseType == ResponseType.stream
        ? _openAiStreamBody()
        : _openAiCompleteBody();
  }

  static ResponseBody _openAiStreamBody() => ResponseBody.fromString(
    'data: {"choices":[{"delta":{"content":"from-openai"}}]}\n\n'
    'data: [DONE]\n\n',
    200,
    headers: {
      Headers.contentTypeHeader: ['text/event-stream'],
    },
  );

  static ResponseBody _openAiCompleteBody() => ResponseBody.fromString(
    '{"choices":[{"message":{"content":"from-openai"}}]}',
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  static ResponseBody _anthropicStreamBody() => ResponseBody.fromString(
    'event: content_block_delta\n'
    'data: {"type":"content_block_delta",'
    '"delta":{"type":"text_delta","text":"from-anthropic"}}\n\n'
    'event: message_stop\n'
    'data: {"type":"message_stop"}\n\n',
    200,
    headers: {
      Headers.contentTypeHeader: ['text/event-stream'],
    },
  );

  static ResponseBody _anthropicCompleteBody() => ResponseBody.fromString(
    '{"content":[{"type":"text","text":"from-anthropic"}]}',
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  static ResponseBody _responsesStreamBody() => ResponseBody.fromString(
    'data: {"type":"response.output_text.delta","delta":"from-responses"}\n\n'
    'data: {"type":"response.completed","response":{"status":"completed"}}\n\n',
    200,
    headers: {
      Headers.contentTypeHeader: ['text/event-stream'],
    },
  );

  static ResponseBody _responsesCompleteBody() => ResponseBody.fromString(
    '{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"from-responses"}]}]}',
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  final space = SpaceId.guest();
  late app_db.AppDatabase db;
  late LlmProviderRepository repo;
  late LlmProviderKeyStore keyStore;
  late SwitchingWire wire;
  late DefaultLlmClient client;
  late LlmProfile openAiProfile;
  late LlmProfile anthropicProfile;
  late LlmProfile responsesProfile;

  setUp(() async {
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    repo = LlmProviderRepository(db, now: () => DateTime.utc(2026, 10, 24, 12));
    keyStore = LlmProviderKeyStore(MemorySecureValueStore());

    // The production transport shape: one Dio with no pinned base URL, wired to
    // a fake HttpClientAdapter instead of the network.
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 180),
      ),
    );
    wire = SwitchingWire();
    dio.httpClientAdapter = wire.transport;

    client = DefaultLlmClient(repo, keyStore, {
      LlmProtocol.openAiChatCompletions: OpenAiChatCompletionsAdapter(dio),
      LlmProtocol.anthropicMessages: AnthropicMessagesAdapter(dio),
      LlmProtocol.openAiResponses: OpenAiResponsesAdapter(dio),
    });

    openAiProfile = await repo.createProfile(space, _openAiInput());
    anthropicProfile = await repo.createProfile(space, _anthropicInput());
    responsesProfile = await repo.createProfile(space, _responsesInput());
    await keyStore.write(space, openAiProfile.id, 'openai-key');
    await keyStore.write(space, anthropicProfile.id, 'anthropic-key');
    await keyStore.write(space, responsesProfile.id, 'responses-key');
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'switching active profile changes the next wire request end to end',
    () async {
      final firstText = await client
          .streamReply(space: space, messages: _messages)
          .join();
      await repo.setActiveProfile(space, anthropicProfile.id);
      final secondText = await client
          .streamReply(space: space, messages: _messages)
          .join();

      expect(firstText, 'from-openai');
      expect(secondText, 'from-anthropic');
      expect(wire.requestedUris, [_openAiUri, _anthropicUri]);

      // Each request was shaped by its own real protocol adapter.
      final openAiRequest = wire.transport.requests.first;
      expect(openAiRequest.data['model'], openAiProfile.modelId);
      expect(openAiRequest.data['stream'], isTrue);
      expect(openAiRequest.data['messages'], [
        {'role': 'system', 'content': 'Be concise.'},
        {'role': 'user', 'content': 'Hello'},
      ]);
      expect(openAiRequest.headers['Authorization'], 'Bearer openai-key');

      final anthropicRequest = wire.lastRequest;
      expect(anthropicRequest.data['model'], anthropicProfile.modelId);
      expect(anthropicRequest.data['system'], 'Be concise.');
      expect(anthropicRequest.data['messages'], [
        {'role': 'user', 'content': 'Hello'},
      ]);
      expect(anthropicRequest.headers['x-api-key'], 'anthropic-key');
      expect(
        anthropicRequest.headers['anthropic-version'],
        anthropicProfile.anthropicVersion,
      );
    },
  );

  test('an in-flight request keeps its profile when the active profile changes', () async {
    final release = wire.holdNextRequest();
    final firstReply = client
        .streamReply(space: space, messages: _messages)
        .toList();
    await wire.firstRequestSeen;

    await repo.setActiveProfile(space, anthropicProfile.id);

    // The request already on the wire is untouched by the switch, and no second
    // request has started yet.
    expect(wire.requestedUris, [_openAiUri]);
    release.complete();

    expect(await firstReply, ['from-openai']);
    expect((await repo.activeProfile(space))?.id, anthropicProfile.id);

    // Only the next request follows the new active profile.
    expect(
      await client.streamReply(space: space, messages: _messages).join(),
      'from-anthropic',
    );
    expect(wire.requestedUris, [_openAiUri, _anthropicUri]);
  });

  test('chat and structured conversation stay on plain replies with zero structured calls', () async {
    // Chat replies and structured-conversation scene design both use the plain
    // text methods; the wire must not carry structured-output parameters.
    await client.completeReply(space: space, messages: _messages);
    await client.streamReply(space: space, messages: _messages).join();

    expect(wire.requestedUris, [_openAiUri, _openAiUri]);
    for (final request in wire.transport.requests) {
      expect(
        request.data.containsKey('response_format'),
        isFalse,
        reason: 'plain chat calls must not use structured output',
      );
      expect(request.data.containsKey('tools'), isFalse);
      expect(request.data.containsKey('tool_choice'), isFalse);
    }

    // Positive control: only the generation channel adds schema parameters.
    final structured = await client.completeStructured(
      space: space,
      messages: _messages,
      schema: const LlmJsonSchema(
        name: 'learning_chunk_generation',
        schema: <String, Object?>{'type': 'object'},
      ),
    );
    expect(structured.rawText, 'from-openai');
    final structuredRequest = wire.lastRequest;
    expect(
      (structuredRequest.data['response_format'] as Map)['type'],
      'json_schema',
    );
  });

  test(
    'switching to the Responses profile shapes the next request as Responses',
    () async {
      await repo.setActiveProfile(space, responsesProfile.id);
      final text = await client
          .streamReply(space: space, messages: _messages)
          .join();
      expect(text, 'from-responses');
      expect(wire.lastRequest.uri.toString(), _responsesUri);
      final body = wire.lastRequest.data as Map;
      expect(body['store'], isFalse);
      expect(body['instructions'], 'Be concise.');
      expect(body['input'], [
        {'role': 'user', 'content': 'Hello'},
      ]);
    },
  );

  test(
    'switching back restores the first protocol on the next request',
    () async {
      await repo.setActiveProfile(space, anthropicProfile.id);
      expect(
        await client.streamReply(space: space, messages: _messages).join(),
        'from-anthropic',
      );

      await repo.setActiveProfile(space, openAiProfile.id);
      expect(
        await client.completeReply(space: space, messages: _messages),
        'from-openai',
      );
      expect(wire.requestedUris, [_anthropicUri, _openAiUri]);
    },
  );
}

LlmProfileInput _openAiInput() {
  return const LlmProfileInput(
    displayName: 'OpenAI endpoint',
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'https://openai.test/v1',
    endpointPath: 'chat/completions',
    modelId: 'gpt-test',
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
  );
}

LlmProfileInput _responsesInput() {
  return const LlmProfileInput(
    displayName: 'Responses endpoint',
    protocol: LlmProtocol.openAiResponses,
    baseUrl: 'https://responses.test/v1',
    endpointPath: 'responses',
    modelId: 'gpt-responses',
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
  );
}

LlmProfileInput _anthropicInput() {
  return const LlmProfileInput(
    displayName: 'Anthropic endpoint',
    protocol: LlmProtocol.anthropicMessages,
    baseUrl: 'https://anthropic.test/v1',
    endpointPath: 'messages',
    modelId: 'claude-test',
    authHeaderName: 'x-api-key',
    authValueTemplate: '{{apiKey}}',
    anthropicVersion: '2026-10-21',
  );
}
