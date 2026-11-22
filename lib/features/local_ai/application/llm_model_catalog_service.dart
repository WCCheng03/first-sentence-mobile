import '../data/llm_model_catalog.dart';
import '../data/llm_provider_key_store.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';

/// Resolves the key needed for a model-list request without exposing it to the
/// widget tree. Editing an existing profile can reuse its securely stored key.
class LlmModelCatalogService {
  const LlmModelCatalogService({required this.catalog, required this.keyStore});

  final LlmModelCatalog catalog;
  final LlmProviderKeyStore keyStore;

  Future<List<String>> fetchModels({
    required SpaceId space,
    required LlmProfileInput input,
    String? apiKey,
    String? profileId,
  }) async {
    var resolvedKey = apiKey?.trim();
    final storedProfileId = profileId?.trim();
    if ((resolvedKey == null || resolvedKey.isEmpty) &&
        storedProfileId != null &&
        storedProfileId.isNotEmpty) {
      resolvedKey = (await keyStore.read(space, storedProfileId))?.trim();
    }
    if (resolvedKey == null || resolvedKey.isEmpty) {
      throw ArgumentError.value(apiKey, 'apiKey', 'must not be empty');
    }
    return catalog.fetchModels(input: input, apiKey: resolvedKey);
  }
}
