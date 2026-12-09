import 'dart:convert';

import '../../../core/ai/cloud_config_repository.dart';
import '../../../core/ai/cloud_credential_store.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../../local_learning/domain/config_transfer.dart';
import '../domain/space_id.dart';
import 'fish_tts_key_store.dart';
import 'llm_provider_repository.dart';
import 'mimo_key_store.dart';

class LlmProviderKeyStorageException implements Exception {
  const LlmProviderKeyStorageException();

  @override
  String toString() => 'LLM API Key 安全存储操作失败';
}

/// Stores one optional API key per space and provider profile.
///
/// Profile rows never contain keys. All values are written to the injected
/// secure store, and storage failures are replaced with a safe exception so a
/// backend error cannot echo the secret.
class LlmProviderKeyStore {
  LlmProviderKeyStore(this._store);

  final SecureValueStore _store;

  static String storageKey(SpaceId space, String profileId) =>
      'llm_api_key:${space.value}:$profileId';

  Future<String?> read(SpaceId space, String profileId) async {
    try {
      return await _store.read(storageKey(space, profileId));
    } catch (_) {
      throw const LlmProviderKeyStorageException();
    }
  }

  /// Reads every non-empty key for [profileIds] as one bundle.
  ///
  /// If any secure-store read fails, no partially read bundle is returned.
  Future<Map<String, String>> readAll(
    SpaceId space,
    Iterable<String> profileIds,
  ) async {
    final result = <String, String>{};
    for (final rawId in profileIds) {
      final profileId = rawId.trim();
      if (profileId.isEmpty || result.containsKey(profileId)) {
        continue;
      }
      final value = await read(space, profileId);
      final trimmed = value?.trim();
      if (trimmed != null && trimmed.isNotEmpty) {
        result[profileId] = trimmed;
      }
    }
    return Map<String, String>.unmodifiable(result);
  }

  /// Reports whether a non-empty key exists without returning it to callers
  /// that only need to render a masked saved state.
  Future<bool> hasKey(SpaceId space, String profileId) async {
    final value = await read(space, profileId);
    return value != null && value.trim().isNotEmpty;
  }

  Future<void> write(SpaceId space, String profileId, String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(apiKey, 'apiKey', 'must not be empty');
    }

    try {
      await _store.write(storageKey(space, profileId), trimmed);
    } catch (_) {
      throw const LlmProviderKeyStorageException();
    }
  }

  /// Validates the whole bundle before writing any key.
  Future<void> writeAll(SpaceId space, Map<String, String> apiKeys) async {
    final normalized = <String, String>{};
    for (final entry in apiKeys.entries) {
      final profileId = entry.key.trim();
      if (profileId.isEmpty) {
        throw ArgumentError('API key bundle contains an empty profile id.');
      }
      final apiKey = entry.value.trim();
      if (apiKey.isEmpty) {
        throw ArgumentError(
          'API key bundle contains an empty key for profile $profileId.',
        );
      }
      if (normalized.containsKey(profileId)) {
        throw ArgumentError(
          'API key bundle contains duplicate profile id $profileId.',
        );
      }
      normalized[profileId] = apiKey;
    }
    final previous = <String, String?>{
      for (final profileId in normalized.keys)
        profileId: await read(space, profileId),
    };
    try {
      for (final entry in normalized.entries) {
        await write(space, entry.key, entry.value);
      }
    } catch (_) {
      await _restoreValues(space, previous);
      rethrow;
    }
  }

  Future<void> clearAll(SpaceId space, Iterable<String> profileIds) async {
    final cleared = <String>{};
    for (final rawId in profileIds) {
      final profileId = rawId.trim();
      if (profileId.isEmpty || !cleared.add(profileId)) {
        continue;
      }
      await delete(space, profileId);
    }
  }

  Future<void> delete(SpaceId space, String profileId) async {
    try {
      await _store.delete(storageKey(space, profileId));
    } catch (_) {
      throw const LlmProviderKeyStorageException();
    }
  }

  Future<void> _restoreValues(
    SpaceId space,
    Map<String, String?> previous,
  ) async {
    final entries = previous.entries.toList(growable: false).reversed;
    for (final entry in entries) {
      try {
        final key = storageKey(space, entry.key);
        final value = entry.value;
        if (value == null) {
          await _store.delete(key);
        } else {
          await _store.write(key, value);
        }
      } catch (_) {
        // Rollback is best effort; the original storage error is reported.
      }
    }
  }
}

/// Coordinates profile transfer with the separate API-key bundle.
///
/// A profile restore records which profile ids existed beforehand so key
/// conflict handling can still distinguish preserved conflicts after the
/// database transaction has completed. Callers must invoke [restoreApiKeys]
/// only after a key bundle was successfully decrypted and the user did not
/// choose to skip it.
class AiSettingsTransferStore {
  factory AiSettingsTransferStore({
    required LlmProviderRepository profiles,
    required LlmProviderKeyStore llmKeys,
    required MimoKeyStore voiceKeys,
    required FishTtsKeyStore fishKeys,
    CloudConfigRepository? cloudConfigs,
    CloudCredentialStore? cloudCredentials,
  }) {
    return AiSettingsTransferStore._(
      profiles,
      llmKeys,
      voiceKeys,
      fishKeys,
      cloudConfigs,
      cloudCredentials,
    );
  }

  AiSettingsTransferStore._(
    this._profiles,
    this._llmKeys,
    this._voiceKeys,
    this._fishKeys,
    this._cloudConfigs,
    this._cloudCredentials,
  );

  final LlmProviderRepository _profiles;
  final LlmProviderKeyStore _llmKeys;
  final MimoKeyStore _voiceKeys;
  final FishTtsKeyStore _fishKeys;
  final CloudConfigRepository? _cloudConfigs;
  final CloudCredentialStore? _cloudCredentials;
  final Map<String, _AiSettingsRestoreContext> _restoreContexts = {};

  Future<TransferAiSettings> snapshotAiSettings(SpaceId space) =>
      _profiles.snapshotAiSettings(space);

  Future<TransferApiKeys> readApiKeys(SpaceId space) async {
    final profiles = await _profiles.listProfiles(space, includeArchived: true);
    final llmKeys = await _llmKeys.readAll(
      space,
      profiles.map((profile) => profile.id),
    );
    final voiceKey = _trimToNull(await _voiceKeys.read(space));
    final fishKey = _trimToNull(await _fishKeys.read(space));
    final cloudKeys = await _readCloudCredentials(space);
    return TransferApiKeys(
      llmProfiles: llmKeys,
      fishApiKey: fishKey,
      cloudCredentials: cloudKeys,
      voiceApiKey: voiceKey,
    );
  }

  /// Captures profile ids whose secure-storage keys belong to this space.
  Future<Set<String>> snapshotProfileIds(SpaceId space) async {
    final profiles = await _profiles.listProfiles(space, includeArchived: true);
    return Set<String>.unmodifiable(profiles.map((profile) => profile.id));
  }

  /// Clears secure-storage keys for profiles, MiMo voice, and Fish Audio.
  Future<void> clearApiKeys(SpaceId space, Iterable<String> profileIds) async {
    await _llmKeys.clearAll(space, profileIds);
    await _voiceKeys.clear(space);
    await _fishKeys.clear(space);
    final configs = _cloudConfigs;
    final credentials = _cloudCredentials;
    if (configs != null && credentials != null) {
      for (final modality in const [AiModality.asr, AiModality.tts]) {
        for (final config in await configs.list(
          space,
          modality,
          includeArchived: true,
        )) {
          await credentials.clear(config.ref);
        }
      }
    }
  }

  Future<void> restoreAiSettings({
    required SpaceId space,
    required TransferAiSettings settings,
    required TransferConflictMode mode,
  }) async {
    final before = await _profiles.listProfiles(space);
    final previousProfileIds = {for (final profile in before) profile.id};
    final importedProfileIds = <String>{
      for (final record in settings.profiles)
        if (record['id'] case final String id)
          if (id.trim().isNotEmpty) id.trim(),
    };

    await _profiles.restoreAiSettings(
      space: space,
      settings: settings,
      mode: mode,
    );
    _restoreContexts[space.value] = _AiSettingsRestoreContext(
      previousProfileIds: previousProfileIds,
      importedProfileIds: importedProfileIds,
    );
  }

  Future<void> restoreApiKeys({
    required SpaceId space,
    required TransferApiKeys keys,
    required TransferConflictMode mode,
    AiConfigRestoreResult? configResult,
  }) async {
    if (configResult != null) {
      await _restoreApiKeysForConfigRestore(
        space: space,
        keys: keys,
        result: configResult,
      );
      return;
    }
    final context = _restoreContexts.remove(space.value);
    final currentProfiles = await _profiles.listProfiles(space);
    final currentIds = {for (final profile in currentProfiles) profile.id};
    final previousIds = context?.previousProfileIds ?? currentIds;
    final importedIds = context?.importedProfileIds ?? currentIds;
    final importedKeys = _normalizeApiKeyBundle(
      keys.llmProfiles,
      allowedProfileIds: importedIds,
    );
    final voiceKey = _trimToNull(keys.voiceApiKey);
    final fishKey = _trimToNull(keys.fishApiKey);

    final llmWrites = <String, String>{};
    final llmDeletes = <String>{};
    var voiceWrite = false;
    var voiceDelete = false;
    var fishWrite = false;
    var fishDelete = false;
    String? previousVoice;
    String? previousFish;

    switch (mode) {
      case TransferConflictMode.mergeKeepLocal:
        final newProfileIds = importedIds.difference(previousIds);
        final existingImportedKeys = await _llmKeys.readAll(space, importedIds);
        llmWrites.addAll(<String, String>{
          for (final entry in importedKeys.entries)
            if (newProfileIds.contains(entry.key) ||
                !existingImportedKeys.containsKey(entry.key))
              entry.key: entry.value,
        });
        if (voiceKey != null) {
          previousVoice = _trimToNull(await _voiceKeys.read(space));
          voiceWrite = previousVoice == null;
        }
        if (fishKey != null) {
          previousFish = _trimToNull(await _fishKeys.read(space));
          fishWrite = previousFish == null;
        }
      case TransferConflictMode.mergeUseImport:
        llmWrites.addAll(importedKeys);
        llmDeletes.addAll(
          importedIds.where(
            (id) => previousIds.contains(id) && !importedKeys.containsKey(id),
          ),
        );
        previousVoice = _trimToNull(await _voiceKeys.read(space));
        voiceWrite = voiceKey != null;
        voiceDelete = voiceKey == null && previousVoice != null;
        previousFish = _trimToNull(await _fishKeys.read(space));
        fishWrite = fishKey != null;
        fishDelete = fishKey == null && previousFish != null;
      case TransferConflictMode.replaceCategory:
        llmWrites.addAll(importedKeys);
        llmDeletes.addAll(
          previousIds.where((id) => !importedKeys.containsKey(id)),
        );
        previousVoice = _trimToNull(await _voiceKeys.read(space));
        voiceWrite = voiceKey != null;
        voiceDelete = voiceKey == null && previousVoice != null;
        previousFish = _trimToNull(await _fishKeys.read(space));
        fishWrite = fishKey != null;
        fishDelete = fishKey == null && previousFish != null;
    }

    final changedLlmIds = <String>{...llmWrites.keys, ...llmDeletes};
    final previousLlm = <String, String?>{
      for (final profileId in changedLlmIds)
        profileId: await _llmKeys.read(space, profileId),
    };

    try {
      await _llmKeys.writeAll(space, llmWrites);
      for (final profileId in llmDeletes) {
        await _llmKeys.delete(space, profileId);
      }
      if (voiceWrite) {
        await _voiceKeys.write(space, voiceKey!);
      } else if (voiceDelete) {
        await _voiceKeys.clear(space);
      }
      if (fishWrite) {
        await _fishKeys.write(space, fishKey!);
      } else if (fishDelete) {
        await _fishKeys.clear(space);
      }
    } catch (_) {
      await _llmKeys._restoreValues(space, previousLlm);
      if (voiceWrite || voiceDelete) {
        try {
          if (previousVoice == null) {
            await _voiceKeys.clear(space);
          } else {
            await _voiceKeys.write(space, previousVoice);
          }
        } catch (_) {
          // Voice rollback is best effort; the original error remains primary.
        }
      }
      if (fishWrite || fishDelete) {
        try {
          if (previousFish == null) {
            await _fishKeys.clear(space);
          } else {
            await _fishKeys.write(space, previousFish);
          }
        } catch (_) {
          // Fish rollback is best effort; the original error is primary.
        }
      }
      rethrow;
    }
    await _restoreCloudCredentials(space, keys, mode);
  }

  Future<void> _restoreApiKeysForConfigRestore({
    required SpaceId space,
    required TransferApiKeys keys,
    required AiConfigRestoreResult result,
  }) async {
    final configs = _cloudConfigs;
    final credentials = _cloudCredentials;
    if (configs == null || credentials == null) {
      return;
    }

    final llmWrites = <String, String>{};
    for (final entry in result.importedRefMap.entries) {
      if (entry.key.modality != AiModality.llm) {
        continue;
      }
      final sourceId = entry.key.id;
      final key = _trimToNull(keys.llmProfiles[sourceId]);
      if (key != null) {
        llmWrites[entry.value.id] = key;
      }
    }
    final unknownLlmKeys = keys.llmProfiles.keys.where(
      (id) => !result.importedRefMap.keys.any(
        (ref) => ref.modality == AiModality.llm && ref.id == id,
      ),
    );
    if (unknownLlmKeys.isNotEmpty) {
      throw ArgumentError(
        'API key bundle references a profile outside the imported AI settings.',
      );
    }

    final cloudWrites = <CloudConfigRef, String>{};
    String? legacyVoiceKey;
    String? legacyFishKey;
    for (final entry in result.importedRefMap.entries) {
      if (entry.key.modality == AiModality.llm) {
        continue;
      }
      final identity = result.importedCredentialTargets[entry.key];
      if (identity == null || identity.isEmpty) {
        continue;
      }
      var key = _trimToNull(
        keys.cloudCredentials[_cloudTransferKeyFor(entry.key, identity)],
      );
      final isMimoAsr =
          entry.key.modality == AiModality.asr &&
          entry.key.id == CloudBuiltInConfigs.mimoAsrId;
      final isMimoTts =
          entry.key.modality == AiModality.tts &&
          entry.key.id == CloudBuiltInConfigs.mimoTtsId;
      final isFish =
          entry.key.modality == AiModality.tts &&
          entry.key.id == CloudBuiltInConfigs.fishTtsId;
      if (key == null && (isMimoAsr || isMimoTts)) {
        key = _trimToNull(keys.voiceApiKey);
        legacyVoiceKey ??= key;
      }
      if (key == null && isFish) {
        key = _trimToNull(keys.fishApiKey);
        legacyFishKey ??= key;
      }
      if (key != null) {
        cloudWrites[entry.value] = key;
      }
    }

    // Write before clearing so a secure-storage interruption cannot remove a
    // key that the newly restored history still needs.
    if (llmWrites.isNotEmpty) {
      await _llmKeys.writeAll(space, llmWrites);
    }
    for (final entry in cloudWrites.entries) {
      final config = await configs.find(entry.key);
      if (config == null) {
        throw ArgumentError(
          'API key bundle targets a cloud config that is not present.',
        );
      }
      await credentials.write(config, entry.value);
    }
    if (legacyVoiceKey != null) {
      await _voiceKeys.write(space, legacyVoiceKey);
    }
    if (legacyFishKey != null) {
      await _fishKeys.write(space, legacyFishKey);
    }

    for (final ref in result.credentialRefsToDelete) {
      if (ref.space != space) {
        continue;
      }
      await credentials.clear(ref);
    }
  }

  String _cloudTransferKeyFor(CloudConfigRef ref, String identity) {
    final target = base64Url.encode(utf8.encode(identity)).replaceAll('=', '');
    return '${ref.modality.name}/${ref.id}/$target';
  }

  Future<Map<String, String>> _readCloudCredentials(SpaceId space) async {
    final configs = _cloudConfigs;
    final credentials = _cloudCredentials;
    if (configs == null || credentials == null) {
      return const <String, String>{};
    }
    final result = <String, String>{};
    for (final modality in const [AiModality.asr, AiModality.tts]) {
      for (final config in await configs.list(
        space,
        modality,
        includeArchived: true,
      )) {
        final snapshot = CloudEngineSnapshot.fromConfig(config);
        final key = await credentials.readFor(snapshot);
        if (key != null && key.trim().isNotEmpty) {
          result[_cloudTransferKey(snapshot)] = key.trim();
        }
      }
    }
    return Map<String, String>.unmodifiable(result);
  }

  Future<void> _restoreCloudCredentials(
    SpaceId space,
    TransferApiKeys keys,
    TransferConflictMode mode,
  ) async {
    final configs = _cloudConfigs;
    final credentials = _cloudCredentials;
    if (configs == null || credentials == null) {
      return;
    }
    final current = <CloudProviderConfig>[];
    for (final modality in const [AiModality.asr, AiModality.tts]) {
      current.addAll(
        await configs.list(space, modality, includeArchived: true),
      );
    }
    if (mode == TransferConflictMode.replaceCategory) {
      for (final config in current) {
        await credentials.clear(config.ref);
      }
    }
    for (final config in current) {
      final snapshot = CloudEngineSnapshot.fromConfig(config);
      final key = keys.cloudCredentials[_cloudTransferKey(snapshot)];
      if (key != null && key.trim().isNotEmpty) {
        await credentials.write(config, key.trim());
      }
    }
  }

  String _cloudTransferKey(CloudEngineSnapshot snapshot) {
    final target = base64Url
        .encode(utf8.encode(snapshot.credentialTargetIdentity))
        .replaceAll('=', '');
    return '${snapshot.modality.name}/${snapshot.ref.id}/$target';
  }

  Map<String, String> _normalizeApiKeyBundle(
    Map<String, String> keys, {
    required Set<String> allowedProfileIds,
  }) {
    final normalized = <String, String>{};
    for (final entry in keys.entries) {
      final profileId = entry.key.trim();
      if (profileId.isEmpty || !allowedProfileIds.contains(profileId)) {
        throw ArgumentError(
          'API key bundle references a profile outside the imported AI settings.',
        );
      }
      final apiKey = entry.value.trim();
      if (apiKey.isEmpty) {
        throw ArgumentError(
          'API key bundle contains an empty key for profile $profileId.',
        );
      }
      if (normalized.containsKey(profileId)) {
        throw ArgumentError(
          'API key bundle contains duplicate profile id $profileId.',
        );
      }
      normalized[profileId] = apiKey;
    }
    return normalized;
  }

  String? _trimToNull(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}

class _AiSettingsRestoreContext {
  const _AiSettingsRestoreContext({
    required this.previousProfileIds,
    required this.importedProfileIds,
  });

  final Set<String> previousProfileIds;
  final Set<String> importedProfileIds;
}
