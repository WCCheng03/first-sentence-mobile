import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import '../domain/structured_llm_models.dart';
import 'anthropic_messages_adapter.dart';
import 'llm_json_object_parser.dart';
import 'llm_protocol_adapter.dart';
import 'openai_chat_completions_adapter.dart';
import 'structured_llm_protocol_adapter.dart';

/// Structured client bound to a task-start profile snapshot.
///
/// It is safe to construct in the foreground-service isolate: it never reads a
/// repository or falls back to a different profile.
class PinnedStructuredLlmClient implements StructuredLlmClient {
  PinnedStructuredLlmClient({
    required this.profile,
    required this.apiKey,
    Dio? dio,
    Map<LlmProtocol, LlmProtocolAdapter>? adapters,
  }) : _adapters = Map.unmodifiable(
         adapters ??
             <LlmProtocol, LlmProtocolAdapter>{
               LlmProtocol.openAiChatCompletions: OpenAiChatCompletionsAdapter(
                 dio ?? _defaultDio(),
               ),
               LlmProtocol.anthropicMessages: AnthropicMessagesAdapter(
                 dio ?? _defaultDio(),
               ),
             },
       );

  final LlmProfile profile;
  final String? apiKey;
  final Map<LlmProtocol, LlmProtocolAdapter> _adapters;

  static Dio _defaultDio() => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      sendTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 10),
    ),
  );

  @override
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
  }) async {
    final adapter = _adapters[profile.protocol];
    if (adapter == null) {
      throw const LlmException(LlmFailureKind.configuration);
    }

    if (adapter is StructuredLlmProtocolAdapter) {
      final structuredAdapter = adapter as StructuredLlmProtocolAdapter;
      onCall?.call(StructuredLlmCallKind.primary);
      try {
        return await structuredAdapter.completeStructured(
          profile: profile,
          apiKey: apiKey,
          messages: messages,
          schema: schema,
          mode: _structuredModeFor(profile.protocol),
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
      messages: messages,
      cancelToken: cancelToken,
    );
  }

  static bool _shouldRetryAsPlainJson(LlmException error) =>
      error.statusCode == 400 || error.statusCode == 422;

  Future<StructuredLlmResult> _completeWithJsonOnlyPrompt({
    required LlmProtocolAdapter adapter,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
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
}

StructuredOutputMode _structuredModeFor(LlmProtocol protocol) =>
    switch (protocol) {
      LlmProtocol.anthropicMessages => StructuredOutputMode.toolCall,
      LlmProtocol.openAiChatCompletions => StructuredOutputMode.jsonSchema,
    };
