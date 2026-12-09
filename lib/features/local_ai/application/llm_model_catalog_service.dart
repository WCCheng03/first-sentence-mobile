import '../data/llm_model_catalog.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../data/llm_provider_key_store.dart';
import '../data/llm_provider_repository.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';

/// Resolves the key needed for a model-list request without exposing it to the
/// widget tree. Editing an existing profile can reuse its securely stored key.
class LlmModelCatalogService {
  const LlmModelCatalogService({
    required this.catalog,
    required this.keyStore,
    required this.profiles,
  });

  final LlmModelCatalog catalog;
  final LlmProviderKeyStore keyStore;
  final LlmProviderRepository profiles;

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
      final stored = await profiles.findProfile(space, storedProfileId);
      if (stored != null &&
          _credentialTargetIdentity(stored.toInput()) ==
              _credentialTargetIdentity(input)) {
        resolvedKey = (await keyStore.read(space, storedProfileId))?.trim();
      }
    }
    if (resolvedKey == null || resolvedKey.isEmpty) {
      throw ArgumentError.value(apiKey, 'apiKey', 'must not be empty');
    }
    return catalog.fetchModels(input: input, apiKey: resolvedKey);
  }

  String _credentialTargetIdentity(LlmProfileInput input) {
    final endpoint = CloudEndpoint(
      baseUrl: input.baseUrl,
      path: input.endpointPath,
    );
    final auth = input.authHeaderName == null || input.authValueTemplate == null
        ? const CloudAuthConfig.none()
        : CloudAuthConfig.header(
            headerName: input.authHeaderName!,
            valueTemplate: input.authValueTemplate!,
          );
    return '${endpoint.normalizedKey}|${auth.normalizedKey}';
  }
}
