import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/llm_connection_tester.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

const draft = LlmProfileInput(
  displayName: 'Draft',
  protocol: LlmProtocol.openAiChatCompletions,
  baseUrl: 'https://api.openai.com/v1',
  endpointPath: 'chat/completions',
  modelId: 'gpt-draft',
  authHeaderName: 'Authorization',
  authValueTemplate: 'Bearer {{apiKey}}',
  maxOutputTokens: 4096,
);

void main() {
  test('success uses a one-off 16-token non-streaming request', () async {
    final adapter = TesterProtocolAdapter(completeText: 'OK');
    final tester = LlmConnectionTester({
      LlmProtocol.openAiChatCompletions: adapter,
    });

    final result = await tester.test(input: draft, apiKey: 'draft-key');

    expect(result.ok, isTrue);
    expect(result.failureKind, isNull);
    expect(result.safeMessage, isEmpty);
    expect(adapter.streamCalls, 0);
    expect(adapter.completeCalls, 1);
    expect(adapter.lastProfile?.protocol, LlmProtocol.openAiChatCompletions);
    expect(adapter.lastProfile?.maxOutputTokens, 16);
    expect(adapter.lastProfile?.modelId, 'gpt-draft');
    expect(adapter.lastApiKey, 'draft-key');
    expect(adapter.lastMessages, hasLength(2));
    expect(adapter.lastMessages?[0].role, LlmRole.system);
    expect(adapter.lastMessages?[1].role, LlmRole.user);
    expect(
      adapter.lastMessages?.every(
        (message) => message.content.trim().isNotEmpty,
      ),
      isTrue,
    );
    expect(adapter.lastCancelToken, isNull);
  });

  test('typed provider failures become safe results', () async {
    final adapter = TesterProtocolAdapter(completeText: 'unused');
    final tester = LlmConnectionTester({
      LlmProtocol.openAiChatCompletions: adapter,
    });
    final failures = {
      LlmFailureKind.unauthorized: 401,
      LlmFailureKind.modelOrEndpointNotFound: 404,
      LlmFailureKind.rateLimited: 429,
      LlmFailureKind.network: null,
    };

    for (final entry in failures.entries) {
      const safeMessage = 'Safe connection-test message';
      adapter.completeError = LlmException(
        entry.key,
        statusCode: entry.value,
        safeMessage: safeMessage,
      );

      final result = await tester.test(input: draft, apiKey: 'secret');

      expect(result.ok, isFalse);
      expect(result.failureKind, entry.key);
      expect(result.safeMessage, safeMessage);
      expect(result.safeMessage, isNot(contains('secret')));
    }
    expect(adapter.completeCalls, failures.length);
  });

  test('unexpected failures become safe invalidResponse results', () async {
    final adapter = TesterProtocolAdapter(completeText: 'unused')
      ..completeError = StateError('provider body secret-key');
    final tester = LlmConnectionTester({
      LlmProtocol.openAiChatCompletions: adapter,
    });

    final result = await tester.test(input: draft, apiKey: 'secret-key');

    expect(result.ok, isFalse);
    expect(result.failureKind, LlmFailureKind.invalidResponse);
    expect(
      result.safeMessage,
      llmSafeMessageForKind(LlmFailureKind.invalidResponse),
    );
    expect(result.safeMessage, isNot(contains('secret-key')));
    expect(result.safeMessage, isNot(contains('provider body')));
  });

  test('unknown protocol is a safe configuration result', () async {
    final adapter = TesterProtocolAdapter(completeText: 'unused');
    final tester = LlmConnectionTester({
      LlmProtocol.anthropicMessages: adapter,
    });

    final result = await tester.test(input: draft, apiKey: 'secret');

    expect(result.ok, isFalse);
    expect(result.failureKind, LlmFailureKind.configuration);
    expect(
      result.safeMessage,
      llmSafeMessageForKind(LlmFailureKind.configuration),
    );
    expect(adapter.completeCalls, 0);
  });

  test('does not persist the draft profile or key', () async {
    final db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = LlmProviderRepository(
      db,
      now: () => DateTime.utc(2026, 10, 24, 12),
    );
    final secureStore = MemorySecureValueStore();
    final keyStore = LlmProviderKeyStore(secureStore);
    final space = SpaceId.guest();
    final existing = await repo.createProfile(
      space,
      const LlmProfileInput(
        displayName: 'Existing',
        protocol: LlmProtocol.openAiChatCompletions,
        baseUrl: 'https://api.openai.com/v1',
        endpointPath: 'chat/completions',
        modelId: 'gpt-existing',
        authHeaderName: 'Authorization',
        authValueTemplate: 'Bearer {{apiKey}}',
      ),
    );
    await keyStore.write(space, existing.id, 'existing-key');
    final activeBefore = await repo.activeProfile(space);
    final secureValuesBefore = Map<String, String>.of(secureStore.values);

    final tester = LlmConnectionTester({
      LlmProtocol.openAiChatCompletions: TesterProtocolAdapter(
        completeText: 'OK',
      ),
    });
    final result = await tester.test(input: draft, apiKey: 'draft-key');

    expect(result.ok, isTrue);
    final profilesAfter = await repo.listProfiles(space);
    expect(profilesAfter, hasLength(1));
    expect(profilesAfter.single.id, existing.id);
    expect((await repo.activeProfile(space))?.id, activeBefore?.id);
    expect(secureStore.values, secureValuesBefore);
    expect(secureStore.values, hasLength(1));
  });
}

class TesterProtocolAdapter implements LlmProtocolAdapter {
  TesterProtocolAdapter({required this.completeText});

  final String completeText;
  Object? completeError;
  int streamCalls = 0;
  int completeCalls = 0;
  LlmProfile? lastProfile;
  String? lastApiKey;
  List<LlmMessage>? lastMessages;
  CancelToken? lastCancelToken;

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) {
    streamCalls++;
    return const Stream.empty();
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
    lastCancelToken = cancelToken;
    final error = completeError;
    if (error != null) {
      throw error;
    }
    return completeText;
  }
}
