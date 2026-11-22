import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_model_catalog_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_model_catalog.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

const LlmProfileInput _input = LlmProfileInput(
  displayName: 'Test',
  protocol: LlmProtocol.openAiChatCompletions,
  baseUrl: 'https://api.openai.com/v1',
  endpointPath: 'chat/completions',
  modelId: '',
  authHeaderName: 'Authorization',
  authValueTemplate: 'Bearer {{apiKey}}',
);

class _RecordingCatalog implements LlmModelCatalog {
  String? apiKey;
  int calls = 0;

  @override
  Future<List<String>> fetchModels({
    required LlmProfileInput input,
    required String apiKey,
  }) async {
    calls++;
    this.apiKey = apiKey;
    return const ['model-x'];
  }
}

void main() {
  test('uses a typed key for the model request', () async {
    final catalog = _RecordingCatalog();
    final service = LlmModelCatalogService(
      catalog: catalog,
      keyStore: LlmProviderKeyStore(MemorySecureValueStore()),
    );

    await service.fetchModels(
      space: SpaceId.guest(),
      input: _input,
      apiKey: 'typed-key',
    );

    expect(catalog.calls, 1);
    expect(catalog.apiKey, 'typed-key');
  });

  test('falls back to the stored key for an existing profile', () async {
    final catalog = _RecordingCatalog();
    final secure = MemorySecureValueStore();
    final keyStore = LlmProviderKeyStore(secure);
    await keyStore.write(SpaceId.guest(), 'profile-1', 'stored-key');
    final service = LlmModelCatalogService(
      catalog: catalog,
      keyStore: keyStore,
    );

    await service.fetchModels(
      space: SpaceId.guest(),
      input: _input,
      profileId: 'profile-1',
    );

    expect(catalog.apiKey, 'stored-key');
  });

  test('rejects a request without a typed or stored key', () async {
    final service = LlmModelCatalogService(
      catalog: _RecordingCatalog(),
      keyStore: LlmProviderKeyStore(MemorySecureValueStore()),
    );

    await expectLater(
      service.fetchModels(space: SpaceId.guest(), input: _input),
      throwsArgumentError,
    );
  });
}
