import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_model_catalog_service.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_model_catalog.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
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

LlmProviderRepository _profiles(AppDatabase db) =>
    LlmProviderRepository(db, now: () => DateTime.utc(2026, 12, 9));

void main() {
  test('uses a typed key for the model request', () async {
    final catalog = _RecordingCatalog();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final service = LlmModelCatalogService(
      catalog: catalog,
      keyStore: LlmProviderKeyStore(MemorySecureValueStore()),
      profiles: _profiles(db),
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
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final profiles = _profiles(db);
    final profile = await profiles.createProfile(
      SpaceId.guest(),
      _input.copyWith(modelId: 'model-id'),
      id: 'profile-1',
    );
    final secure = MemorySecureValueStore();
    final keyStore = LlmProviderKeyStore(secure);
    await keyStore.write(SpaceId.guest(), profile.id, 'stored-key');
    final service = LlmModelCatalogService(
      catalog: catalog,
      keyStore: keyStore,
      profiles: profiles,
    );

    await service.fetchModels(
      space: SpaceId.guest(),
      input: _input,
      profileId: 'profile-1',
    );

    expect(catalog.apiKey, 'stored-key');
  });

  test('rejects a request without a typed or stored key', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final service = LlmModelCatalogService(
      catalog: _RecordingCatalog(),
      keyStore: LlmProviderKeyStore(MemorySecureValueStore()),
      profiles: _profiles(db),
    );

    await expectLater(
      service.fetchModels(space: SpaceId.guest(), input: _input),
      throwsArgumentError,
    );
  });
  test('does not reuse a stored key after the destination changes', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final profiles = _profiles(db);
    final profile = await profiles.createProfile(
      SpaceId.guest(),
      _input.copyWith(modelId: 'model-id'),
      id: 'profile-1',
    );
    final secure = MemorySecureValueStore();
    await LlmProviderKeyStore(secure)
        .write(SpaceId.guest(), profile.id, 'stored-key');
    final service = LlmModelCatalogService(
      catalog: _RecordingCatalog(),
      keyStore: LlmProviderKeyStore(secure),
      profiles: profiles,
    );

    await expectLater(
      service.fetchModels(
        space: SpaceId.guest(),
        input: _input.copyWith(baseUrl: 'https://changed.example.com/v1'),
        profileId: profile.id,
      ),
      throwsArgumentError,
    );
  });
}
