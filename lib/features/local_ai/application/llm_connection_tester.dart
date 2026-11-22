import '../data/llm_protocol_adapter.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';

/// Tests a draft profile without saving it or its optional API key.
class LlmConnectionTester {
  LlmConnectionTester(Map<LlmProtocol, LlmProtocolAdapter> adapters)
    : _adapters = Map.unmodifiable({...adapters});

  static const int _testMaxOutputTokens = 16;
  static const List<LlmMessage> _testMessages = [
    LlmMessage(LlmRole.system, 'Connection test. Reply briefly.'),
    LlmMessage(LlmRole.user, 'Reply with OK.'),
  ];
  static final DateTime _epoch = DateTime.fromMillisecondsSinceEpoch(
    0,
    isUtc: true,
  );

  final Map<LlmProtocol, LlmProtocolAdapter> _adapters;

  Future<LlmConnectionTestResult> test({
    required LlmProfileInput input,
    String? apiKey,
  }) async {
    final adapter = _adapters[input.protocol];
    if (adapter == null) {
      return _failure(const LlmException(LlmFailureKind.configuration));
    }

    try {
      final profile = LlmProfile(
        id: 'connection-test',
        spaceId: SpaceId.guest(),
        displayName: input.displayName,
        protocol: input.protocol,
        baseUrl: input.baseUrl,
        endpointPath: input.endpointPath,
        modelId: input.modelId,
        authHeaderName: input.authHeaderName,
        authValueTemplate: input.authValueTemplate,
        anthropicVersion: input.anthropicVersion,
        maxOutputTokens: _testMaxOutputTokens,
        extraHeaders: Map.unmodifiable(input.extraHeaders),
        extraQuery: Map.unmodifiable(input.extraQuery),
        createdAt: _epoch,
        updatedAt: _epoch,
      );

      await adapter.complete(
        profile: profile,
        apiKey: apiKey,
        messages: _testMessages,
      );
      return const LlmConnectionTestResult(ok: true);
    } on LlmException catch (error) {
      return _failure(error);
    } catch (_) {
      return _failure(const LlmException(LlmFailureKind.invalidResponse));
    }
  }

  static LlmConnectionTestResult _failure(LlmException error) {
    return LlmConnectionTestResult(
      ok: false,
      failureKind: error.kind,
      safeMessage: error.safeMessage,
    );
  }
}
