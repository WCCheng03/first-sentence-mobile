import 'dart:async';

import '../../features/local_ai/data/llm_provider_key_store.dart';
import '../../features/local_ai/data/mimo_key_store.dart';
import '../../features/local_ai/domain/space_id.dart';
import '../db/app_database.dart';
import 'cloud_config_repository.dart';
import 'cloud_engine_config.dart';

class CloudCredentialStorageException implements Exception {
  const CloudCredentialStorageException();

  @override
  String toString() => '云端引擎凭证安全存储操作失败';
}

class CloudCredentialTargetMismatchException implements Exception {
  const CloudCredentialTargetMismatchException();

  @override
  String toString() => '云端引擎配置的请求地址已变化，请重新填写凭证';
}

class CloudCredentialStore {
  CloudCredentialStore(
    this._database, {
    this.secureStore,
    CloudConfigRepository Function()? repository,
  }) : _repositoryFactory = repository;

  final AppDatabase _database;
  final SecureValueStore? secureStore;
  final CloudConfigRepository Function()? _repositoryFactory;

  SecureValueStore get _secure {
    final supplied = secureStore;
    if (supplied != null) {
      return supplied;
    }
    throw StateError(
      'CloudCredentialStore requires a secure store for credential access.',
    );
  }

  CloudConfigRepository get _repository =>
      _repositoryFactory?.call() ?? CloudConfigRepository(_database);

  Future<void> ensureBuiltIns(SpaceId space) =>
      _repository.ensureBuiltIns(space);

  Future<CloudProviderConfig?> findBuiltIn(
    SpaceId space,
    AiModality modality,
    String id,
  ) => _repository.find(
    CloudConfigRef(space: space, modality: modality, id: id),
  );

  Future<CloudProviderConfig> saveForTesting(CloudProviderConfig config) =>
      _repository.save(config);

  static String credentialStorageKey(
    SpaceId space,
    AiModality modality,
    String configId,
  ) => 'cloud_credential:${space.value}:${modality.name}:$configId';

  static String migrationClaimKey(
    SpaceId space,
    AiModality modality,
    String configId,
  ) =>
      'cloud_credential_migration_claim:${space.value}:${modality.name}:$configId';

  static String migrationDoneKey(
    SpaceId space,
    AiModality modality,
    String configId,
  ) =>
      'cloud_credential_migration_done:${space.value}:${modality.name}:$configId';

  Future<String?> readFor(CloudEngineSnapshot snapshot) async {
    final current = await _repository.find(snapshot.ref);
    if (current == null ||
        current.credentialTargetIdentity != snapshot.credentialTargetIdentity) {
      throw const CloudCredentialTargetMismatchException();
    }
    if (snapshot.modality == AiModality.llm) {
      return LlmProviderKeyStore(_secure)
          .read(snapshot.ref.space, snapshot.ref.id);
    }
    return _readSlot(snapshot.ref);
  }

  Future<void> write(CloudProviderConfig config, String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(apiKey, 'apiKey', 'must not be empty');
    }
    if (config.modality == AiModality.llm) {
      await LlmProviderKeyStore(_secure)
          .write(config.space, config.id, trimmed);
      return;
    }
    try {
      await _secure.write(
        credentialStorageKey(config.space, config.modality, config.id),
        trimmed,
      );
    } catch (_) {
      throw const CloudCredentialStorageException();
    }
  }

  Future<void> copyFishTtsCredentialToAsr({
    required CloudProviderConfig source,
    required CloudProviderConfig target,
  }) async {
    if (source.space != target.space ||
        source.modality != AiModality.tts ||
        source.adapterType != CloudAdapterType.fishTts ||
        source.id != CloudBuiltInConfigs.fishTtsId ||
        target.modality != AiModality.asr ||
        target.adapterType != CloudAdapterType.fishAsr ||
        target.id != CloudBuiltInConfigs.fishAsrId) {
      throw ArgumentError('Fish TTS to Fish ASR credential copy is invalid.');
    }
    final currentTarget = await _repository.find(target.ref);
    if (currentTarget == null ||
        currentTarget.credentialTargetIdentity !=
            target.credentialTargetIdentity) {
      throw ArgumentError('The Fish ASR credential target is stale.');
    }

    try {
      final value = await readFor(CloudEngineSnapshot.fromConfig(source));
      if (value == null || value.trim().isEmpty) {
        throw const CloudCredentialStorageException();
      }
      await write(target, value);
    } on CloudCredentialStorageException {
      rethrow;
    } catch (_) {
      throw const CloudCredentialStorageException();
    }
  }

  Future<void> clear(CloudConfigRef ref) async {
    if (ref.modality == AiModality.llm) {
      await LlmProviderKeyStore(_secure).delete(ref.space, ref.id);
      return;
    }
    try {
      await _secure.delete(
        credentialStorageKey(ref.space, ref.modality, ref.id),
      );
    } catch (_) {
      throw const CloudCredentialStorageException();
    }
  }

  /// Copies the retired voice-wide keys into the built-in voice slots.
  ///
  /// A claim is written before any value so an interrupted first attempt can
  /// never restore a slot the user cleared. The claim deliberately remains
  /// when the final marker write fails; the next launch sees the claimed slot
  /// and records completion without copying the legacy value again.
  Future<void> migrateLegacyVoiceCredentials(SpaceId space) async {
    await ensureBuiltIns(space);
    await _migrateSlot(
      ref: CloudConfigRef(
        space: space,
        modality: AiModality.asr,
        id: CloudBuiltInConfigs.mimoAsrId,
      ),
      legacyKey: MimoKeyStore.storageKey(space),
    );
    await _migrateSlot(
      ref: CloudConfigRef(
        space: space,
        modality: AiModality.tts,
        id: CloudBuiltInConfigs.mimoTtsId,
      ),
      legacyKey: MimoKeyStore.storageKey(space),
    );
    await _migrateSlot(
      ref: CloudConfigRef(
        space: space,
        modality: AiModality.tts,
        id: CloudBuiltInConfigs.fishTtsId,
      ),
      legacyKey: 'fish_tts_api_key:${space.value}',
    );
  }

  Future<void> _migrateSlot({
    required CloudConfigRef ref,
    required String legacyKey,
  }) async {
    final doneKey = migrationDoneKey(ref.space, ref.modality, ref.id);
    final claimKey = migrationClaimKey(ref.space, ref.modality, ref.id);
    try {
      if (await _secure.read(doneKey) != null) {
        return;
      }
      final claimed = await _secure.read(claimKey) != null;
      if (claimed) {
        await _secure.write(doneKey, 'done');
        return;
      }
      await _secure.write(claimKey, 'claimed');
    } catch (_) {
      throw const CloudCredentialStorageException();
    }

    var targetWritten = false;
    try {
      final targetKey = credentialStorageKey(ref.space, ref.modality, ref.id);
      final existing = await _secure.read(targetKey);
      if (existing == null || existing.trim().isEmpty) {
        final legacy = await _secure.read(legacyKey);
        if (legacy != null && legacy.trim().isNotEmpty) {
          await _secure.write(targetKey, legacy.trim());
          targetWritten = true;
        }
      } else {
        targetWritten = true;
      }
      await _secure.write(doneKey, 'done');
    } catch (_) {
      if (!targetWritten) {
        try {
          await _secure.delete(claimKey);
        } catch (_) {
          // Best effort: the safe exception below remains the primary result.
        }
      }
      throw const CloudCredentialStorageException();
    }
  }

  Future<String?> _readSlot(CloudConfigRef ref) async {
    try {
      final value = await _secure.read(
        credentialStorageKey(ref.space, ref.modality, ref.id),
      );
      final trimmed = value?.trim();
      return trimmed == null || trimmed.isEmpty ? null : trimmed;
    } catch (_) {
      throw const CloudCredentialStorageException();
    }
  }
}
