import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

void main() {
  test('protocol and failure wire values are stable', () {
    expect(LlmProtocol.openAiChatCompletions.wire, 'openai_chat_completions');
    expect(LlmProtocol.anthropicMessages.wire, 'anthropic_messages');
    expect(LlmFailureKind.cancelled.name, 'cancelled');
  });

  test('protocol wire values round-trip and reject unknown protocols', () {
    for (final protocol in LlmProtocol.values) {
      expect(LlmProtocol.fromWire(protocol.wire), protocol);
    }
    expect(() => LlmProtocol.fromWire('responses'), throwsArgumentError);
  });

  test('profile defaults match the protocol-agnostic contract', () {
    final profile = LlmProfile(
      id: 'profile-1',
      spaceId: SpaceId.guest(),
      displayName: 'OpenAI',
      protocol: LlmProtocol.openAiChatCompletions,
      baseUrl: 'https://api.openai.com/v1',
      endpointPath: 'chat/completions',
      modelId: 'user-supplied-model',
      createdAt: _createdAt,
      updatedAt: _createdAt,
    );
    expect(profile.maxOutputTokens, 4096);
    expect(profile.extraHeaders, isEmpty);
    expect(profile.extraQuery, isEmpty);
    expect(profile.authHeaderName, isNull);
    expect(profile.authValueTemplate, isNull);
    expect(profile.anthropicVersion, isNull);
  });

  test('toInput keeps user-editable fields and drops stored identity', () {
    final profile = _profile();
    final input = profile.toInput();
    expect(input.displayName, profile.displayName);
    expect(input.protocol, profile.protocol);
    expect(input.baseUrl, profile.baseUrl);
    expect(input.endpointPath, profile.endpointPath);
    expect(input.modelId, profile.modelId);
    expect(input.authHeaderName, profile.authHeaderName);
    expect(input.authValueTemplate, profile.authValueTemplate);
    expect(input.anthropicVersion, profile.anthropicVersion);
    expect(input.maxOutputTokens, profile.maxOutputTokens);
    expect(input.extraHeaders, profile.extraHeaders);
    expect(input.extraQuery, profile.extraQuery);
  });

  test('profile copyWith replaces only the requested fields', () {
    final profile = _profile();
    final renamed = profile.copyWith(displayName: 'Renamed', updatedAt: _later);
    expect(renamed.displayName, 'Renamed');
    expect(renamed.updatedAt, _later);
    expect(renamed.id, profile.id);
    expect(renamed.spaceId, profile.spaceId);
    expect(renamed.createdAt, profile.createdAt);
    expect(renamed.baseUrl, profile.baseUrl);
    expect(renamed.maxOutputTokens, profile.maxOutputTokens);
  });

  test('input copyWith drafts edits without mutating the source', () {
    final input = _profile().toInput();
    final drafted = input.copyWith(
      modelId: 'claude-sonnet-4-5',
      maxOutputTokens: 16,
    );
    expect(drafted.modelId, 'claude-sonnet-4-5');
    expect(drafted.maxOutputTokens, 16);
    expect(drafted.displayName, input.displayName);
    expect(drafted.baseUrl, input.baseUrl);
    expect(input.modelId, isNot('claude-sonnet-4-5'));
    expect(input.maxOutputTokens, 4096);
  });

  test('messages, exceptions and test results carry safe data only', () {
    const message = LlmMessage(LlmRole.assistant, 'hello');
    expect(message.role, LlmRole.assistant);
    expect(message.content, 'hello');

    const failure = LlmException(
      LlmFailureKind.rateLimited,
      statusCode: 429,
      safeMessage: '请求过于频繁，请稍后再试',
    );
    expect(failure.kind, LlmFailureKind.rateLimited);
    expect(failure.statusCode, 429);
    expect(failure.safeMessage, '请求过于频繁，请稍后再试');

    const result = LlmConnectionTestResult(
      ok: false,
      failureKind: LlmFailureKind.unauthorized,
      safeMessage: '鉴权失败',
    );
    expect(result.ok, isFalse);
    expect(result.failureKind, LlmFailureKind.unauthorized);
    expect(result.safeMessage, '鉴权失败');
  });

  test('every failure kind maps to its own fixed, key-free copy', () {
    final copyByKind = <String>{};

    for (final kind in LlmFailureKind.values) {
      final message = llmSafeMessageForKind(kind);
      expect(message, isNotEmpty, reason: kind.name);
      // No interpolation point survives in any entry, so a key, a request
      // body or a provider response can never reach the screen through it.
      expect(message, isNot(contains('apiKey')), reason: kind.name);
      expect(message, isNot(contains(r'$')), reason: kind.name);
      copyByKind.add(message);
    }

    expect(copyByKind, hasLength(LlmFailureKind.values.length));
    expect(
      llmSafeMessageForKind(LlmFailureKind.modelOrEndpointNotFound),
      allOf(contains('Base URL'), contains('模型')),
    );
  });

  test('a failure without an explicit message falls back to its kind copy', () {
    for (final kind in LlmFailureKind.values) {
      final failure = LlmException(kind);
      expect(failure.safeMessage, llmSafeMessageForKind(kind));
      expect(failure.toString(), contains(llmSafeMessageForKind(kind)));
    }
  });
}

final DateTime _createdAt = DateTime.utc(2026, 10, 24, 9);
final DateTime _later = DateTime.utc(2026, 10, 24, 10);

LlmProfile _profile() {
  return LlmProfile(
    id: 'profile-1',
    spaceId: SpaceId.guest(),
    displayName: 'OpenRouter',
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'https://openrouter.ai/api/v1',
    endpointPath: 'chat/completions',
    modelId: 'user-supplied-model',
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
    extraHeaders: const {'x-tenant': 't1'},
    extraQuery: const {'api-version': '2024-01-01'},
    createdAt: _createdAt,
    updatedAt: _createdAt,
  );
}
