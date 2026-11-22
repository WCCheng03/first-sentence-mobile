import 'package:dio/dio.dart';

import '../domain/llm_provider_models.dart';

/// Converts the vendor-neutral message list to one provider protocol.
///
/// Implementations own provider JSON parsing. The generic HTTP and SSE
/// primitives only provide transport, framing and failure classification.
abstract interface class LlmProtocolAdapter {
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  });

  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  });
}
