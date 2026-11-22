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

/// Structured completion content plus the unmodified provider text.
///
/// [value] is null when [rawText] is not a JSON object. Callers can retain the
/// raw text for diagnostics even when parsing fails.
class StructuredLlmResult {
  const StructuredLlmResult({required this.value, required this.rawText});

  final Map<String, Object?>? value;
  final String rawText;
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
