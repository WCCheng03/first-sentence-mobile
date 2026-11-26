import 'package:dio/dio.dart';

import 'llm_provider_models.dart';
import 'space_id.dart';

/// Vendor-neutral JSON schema supplied to a structured completion.
class LlmJsonSchema {
  const LlmJsonSchema({
    required this.name,
    required this.schema,
    this.strict = true,
  });

  final String name;
  final Map<String, Object?> schema;
  final bool strict;
}

/// The mechanism that produced a structured completion.
enum StructuredOutputMode { jsonSchema, toolCall, jsonObject, textJson }

/// The provider-reported reason a structured completion stopped.
enum StructuredLlmFinishReason { stop, length, contentFilter, unknown }

/// Structured completion content plus the unmodified provider text.
///
/// [value] is null when [rawText] cannot be decoded as a JSON object. [rawText]
/// is retained for parsing and retry only; it must never enter diagnostics.
class StructuredLlmResult {
  const StructuredLlmResult({
    required this.value,
    required this.rawText,
    this.outputMode = StructuredOutputMode.textJson,
    this.finishReason = StructuredLlmFinishReason.unknown,
  });

  final Map<String, Object?>? value;
  final String rawText;
  final StructuredOutputMode outputMode;
  final StructuredLlmFinishReason finishReason;
}

/// The model request a structured completion is about to issue.
enum StructuredLlmCallKind { primary, jsonOnlyFallback }

/// Called immediately before a structured-completion request is sent.
typedef StructuredLlmCallObserver = void Function(StructuredLlmCallKind kind);

/// Vendor-neutral structured JSON entry point.
abstract interface class StructuredLlmClient {
  Future<StructuredLlmResult> completeStructured({
    required SpaceId space,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
    StructuredLlmCallObserver? onCall,
  });
}
