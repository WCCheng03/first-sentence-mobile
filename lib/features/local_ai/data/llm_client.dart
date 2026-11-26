import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import '../domain/structured_llm_models.dart';
import 'llm_json_object_parser.dart';
import 'llm_protocol_adapter.dart';
import 'llm_provider_key_store.dart';
import 'think_tag_filter.dart';
import 'llm_provider_repository.dart';
import 'structured_llm_protocol_adapter.dart';

/// Vendor-neutral text LLM entry point used by every feature.
abstract interface class LlmClient {
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  });

  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  });
}

/// Resolves the active profile and its key independently for each request.
class DefaultLlmClient implements LlmClient, StructuredLlmClient {
  DefaultLlmClient(
    this._repository,
    this._keyStore,
    Map<LlmProtocol, LlmProtocolAdapter> adapters,
  ) : _adapters = Map.unmodifiable({...adapters});

  final LlmProviderRepository _repository;
  final LlmProviderKeyStore _keyStore;
  final Map<LlmProtocol, LlmProtocolAdapter> _adapters;

  @override
  Stream<String> streamReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async* {
    final request = await _resolveRequest(space);
    final adapter = _adapterFor(request.profile.protocol);
    final filter = ThinkTagFilter();
    await for (final delta in adapter.stream(
      profile: request.profile,
      apiKey: request.apiKey,
      messages: messages,
      cancelToken: cancelToken,
    )) {
      final visible = filter.push(delta);
      if (visible.isNotEmpty) {
        yield visible;
      }
    }
    final tail = filter.flush();
    if (tail.isNotEmpty) {
      yield tail;
    }
  }

  @override
  Future<String> completeReply({
    required SpaceId space,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    final request = await _resolveRequest(space);
    final adapter = _adapterFor(request.profile.protocol);
    final reply = await adapter.complete(
      profile: request.profile,
      apiKey: request.apiKey,
      messages: messages,
      cancelToken: cancelToken,
    );
    final visible = ThinkTagFilter.strip(reply);
    if (visible.isEmpty) {
      // The model only produced reasoning without a visible answer.
      throw const LlmException(LlmFailureKind.invalidResponse);
    }
    return visible;
  }

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
  }) async {
    final request = await _resolveRequest(space);
    final adapter = _adapterFor(request.profile.protocol);

    if (adapter is StructuredLlmProtocolAdapter) {
      final structuredAdapter = adapter as StructuredLlmProtocolAdapter;
      onCall?.call(StructuredLlmCallKind.primary);
      try {
        return await structuredAdapter.completeStructured(
          profile: request.profile,
          apiKey: request.apiKey,
          messages: messages,
          schema: schema,
          mode: _structuredModeFor(request.profile.protocol),
          cancelToken: cancelToken,
        );
      } on LlmException catch (error) {
        if (!_shouldRetryAsPlainJson(error)) {
          rethrow;
        }
      }
      onCall?.call(StructuredLlmCallKind.jsonOnlyFallback);
    } else {
      onCall?.call(StructuredLlmCallKind.primary);
    }

    return _completeWithJsonOnlyPrompt(
      adapter: adapter,
      profile: request.profile,
      apiKey: request.apiKey,
      messages: messages,
      cancelToken: cancelToken,
    );
  }

  static bool _shouldRetryAsPlainJson(LlmException error) =>
      error.statusCode == 400 || error.statusCode == 422;

  Future<StructuredLlmResult> _completeWithJsonOnlyPrompt({
    required LlmProtocolAdapter adapter,
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    required CancelToken? cancelToken,
  }) async {
    const jsonOnlyPrompt =
        'Return only one valid JSON object. '
        'Do not include Markdown fences, commentary, or text outside the '
        'JSON object.';
    final fallbackMessages = [
      ...messages,
      const LlmMessage(LlmRole.system, jsonOnlyPrompt),
    ];
    final rawText = await adapter.complete(
      profile: profile,
      apiKey: apiKey,
      messages: fallbackMessages,
      cancelToken: cancelToken,
    );
    return StructuredLlmResult(
      value: const LlmJsonObjectParser().parse(rawText),
      rawText: rawText,
    );
  }

  Future<_ResolvedLlmRequest> _resolveRequest(SpaceId space) async {
    LlmProfile? profile;
    try {
      profile = await _repository.activeProfile(space);
    } on ArgumentError {
      throw const LlmException(LlmFailureKind.configuration);
    } on FormatException {
      throw const LlmException(LlmFailureKind.configuration);
    }
    if (profile == null) {
      throw const LlmException(LlmFailureKind.configuration);
    }

    try {
      final apiKey = await _keyStore.read(space, profile.id);
      return _ResolvedLlmRequest(profile, apiKey);
    } on LlmProviderKeyStorageException {
      throw const LlmException(LlmFailureKind.configuration);
    }
  }

  LlmProtocolAdapter _adapterFor(LlmProtocol protocol) {
    final adapter = _adapters[protocol];
    if (adapter == null) {
      throw const LlmException(LlmFailureKind.configuration);
    }
    return adapter;
  }
}

class _ResolvedLlmRequest {
  const _ResolvedLlmRequest(this.profile, this.apiKey);

  final LlmProfile profile;
  final String? apiKey;
}

StructuredOutputMode _structuredModeFor(LlmProtocol protocol) =>
    switch (protocol) {
      LlmProtocol.anthropicMessages => StructuredOutputMode.toolCall,
      LlmProtocol.openAiChatCompletions => StructuredOutputMode.jsonSchema,
    };
