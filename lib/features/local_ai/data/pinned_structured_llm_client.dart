import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import '../domain/structured_llm_models.dart';
import 'anthropic_messages_adapter.dart';
import 'llm_protocol_adapter.dart';
import 'openai_chat_completions_adapter.dart';
import 'openai_responses_adapter.dart';
import 'structured_llm_completion_runner.dart';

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
               LlmProtocol.openAiResponses: OpenAiResponsesAdapter(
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
    StructuredOutputModeCache? modeCache,
  }) async {
    final adapter = _adapters[profile.protocol];
    if (adapter == null) {
      throw const LlmException(LlmFailureKind.configuration);
    }
    final configuredKey = apiKey;
    return StructuredLlmCompletionRunner(
      profile: profile,
      apiKey: configuredKey,
      adapter: adapter,
    ).run(
      messages: messages,
      schema: schema,
      cancelToken: cancelToken,
      onCall: onCall,
      modeCache: modeCache,
    );
  }
}
