import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';
import '../domain/structured_llm_models.dart';

/// Optional structured completion capability implemented by real adapters.
///
/// Kept separate from the text protocol interface so existing text-only fakes
/// and adapters continue to satisfy it without new methods.
///
/// Real adapters accept an optional `mode` named parameter. Mode-aware callers
/// pass it explicitly; text-only callers keep the adapter's native default.
abstract interface class StructuredLlmProtocolAdapter {
  Future<StructuredLlmResult> completeStructured({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    required LlmJsonSchema schema,
    CancelToken? cancelToken,
  });
}
