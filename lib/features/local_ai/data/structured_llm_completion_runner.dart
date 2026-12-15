import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';
import '../domain/structured_llm_models.dart';
import 'llm_json_object_parser.dart';
import 'llm_protocol_adapter.dart';
import 'structured_llm_protocol_adapter.dart';

const jsonOnlyPrompt =
    'Return only one valid JSON object. '
    'Do not include Markdown fences, commentary, or text outside the '
    'JSON object.';

/// Runs a structured completion across provider compatibility modes.
///
/// A task-supplied [StructuredOutputModeCache] selects the starting mode and
/// receives the mode that worked. Without a cache, the runner keeps the
/// original one native attempt followed by a text-only fallback.
class StructuredLlmCompletionRunner {
  const StructuredLlmCompletionRunner({
    required this.profile,
    required this.apiKey,
    required this.adapter,
  });

  final LlmProfile profile;
  final String? apiKey;
  final LlmProtocolAdapter adapter;

  Future<StructuredLlmResult> run({
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) {
    Future<StructuredLlmResult> execute() => _runLadder(
      messages: messages,
      schema: schema,
      cancelToken: cancelToken,
      onCall: onCall,
      modeCache: modeCache,
    );
    if (modeCache == null) {
      return execute();
    }
    return modeCache.singleFlight(schema.name, execute);
  }

  Future<StructuredLlmResult> _runLadder({
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
    StructuredOutputModeCache? modeCache,
  }) async {
    final structured = adapter is StructuredLlmProtocolAdapter
        ? adapter as StructuredLlmProtocolAdapter
        : null;
    final modes = modeCache == null
        ? <StructuredOutputMode>[
            if (structured != null) _nativeMode(profile.protocol),
            StructuredOutputMode.textJson,
          ]
        : _ladder(profile.protocol, structured != null);

    var start = 0;
    final cached = modeCache?.modeFor(schema.name);
    if (cached != null) {
      final cachedIndex = modes.indexOf(cached);
      if (cachedIndex >= 0) {
        start = cachedIndex;
      }
    }

    for (var index = start; index < modes.length; index++) {
      final mode = modes[index];
      onCall?.call(
        index == start ? StructuredLlmCallKind.primary : _fallbackKind(mode),
      );

      if (mode == StructuredOutputMode.textJson) {
        final result = await _completeWithJsonOnlyPrompt(
          messages: messages,
          schema: schema,
          cancelToken: cancelToken,
        );
        modeCache?.remember(schema.name, StructuredOutputMode.textJson);
        return result;
      }

      if (structured == null) {
        continue;
      }

      try {
        final result = await structured.completeStructured(
          profile: profile,
          apiKey: apiKey,
          messages: messages,
          schema: schema,
          mode: mode,
          cancelToken: cancelToken,
        );
        modeCache?.remember(schema.name, mode);
        return result;
      } on LlmException catch (error) {
        if (!_allowsModeAdvance(error) || index == modes.length - 1) {
          rethrow;
        }
      }
    }

    // Every ladder ends with textJson, so control never reaches here.
    throw const LlmException(LlmFailureKind.invalidResponse);
  }

  Future<StructuredLlmResult> _completeWithJsonOnlyPrompt({
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
  }) async {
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
      value: const LlmJsonObjectParser().parse(
        rawText,
        expectedRootKeys: _rootKeys(schema),
      ),
      rawText: rawText,
      outputMode: StructuredOutputMode.textJson,
    );
  }

  static List<StructuredOutputMode> _ladder(
    LlmProtocol protocol,
    bool supportsStructured,
  ) {
    if (!supportsStructured) {
      return const [StructuredOutputMode.textJson];
    }
    return switch (protocol) {
      LlmProtocol.openAiChatCompletions => const [
        StructuredOutputMode.jsonSchema,
        StructuredOutputMode.toolCall,
        StructuredOutputMode.jsonObject,
        StructuredOutputMode.textJson,
      ],
      LlmProtocol.openAiResponses => const [
        StructuredOutputMode.jsonSchema,
        StructuredOutputMode.toolCall,
        StructuredOutputMode.jsonObject,
        StructuredOutputMode.textJson,
      ],
      LlmProtocol.anthropicMessages => const [
        StructuredOutputMode.toolCall,
        StructuredOutputMode.textJson,
      ],
    };
  }

  static StructuredOutputMode _nativeMode(LlmProtocol protocol) =>
      switch (protocol) {
        LlmProtocol.anthropicMessages => StructuredOutputMode.toolCall,
        LlmProtocol.openAiResponses => StructuredOutputMode.jsonSchema,
        LlmProtocol.openAiChatCompletions => StructuredOutputMode.jsonSchema,
      };

  static StructuredLlmCallKind _fallbackKind(StructuredOutputMode mode) =>
      switch (mode) {
        StructuredOutputMode.toolCall => StructuredLlmCallKind.toolCallFallback,
        StructuredOutputMode.jsonObject =>
          StructuredLlmCallKind.jsonObjectFallback,
        StructuredOutputMode.textJson => StructuredLlmCallKind.jsonOnlyFallback,
        StructuredOutputMode.jsonSchema => StructuredLlmCallKind.primary,
      };

  static bool _allowsModeAdvance(LlmException error) =>
      (error.statusCode == 400 || error.statusCode == 422) &&
      error.kind == LlmFailureKind.invalidResponse;

  static Set<String> _rootKeys(LlmJsonSchema schema) {
    final properties = schema.schema['properties'];
    if (properties is! Map) {
      return const <String>{};
    }
    return {
      for (final entry in properties.entries)
        if (entry.key is String) entry.key as String,
    };
  }
}
