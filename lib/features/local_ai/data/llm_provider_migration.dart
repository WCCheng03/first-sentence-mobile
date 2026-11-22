import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import 'llm_provider_key_store.dart';
import 'llm_provider_repository.dart';
import 'mimo_key_store.dart';
import 'mimo_service_config.dart';

/// Prefix of the per-space completion marker kept in `sync_state`.
const String legacyMimoMigrationMarkerPrefix =
    'llm_provider.legacy_mimo_migrated.v1';

/// Fixed UUID v5 namespace for the migrated profile id.
///
/// The namespace is part of the stored identity: it must never change, or a
/// retry would create a second profile for the same legacy key.
const String _migrationNamespace = '7d4b8f2a-3c19-4e6b-9a5f-2c1d8e0b6f43';

/// Name fed to UUID v5 next to the space id.
const String _migrationName = 'llm_provider.legacy_mimo_profile.v1';

String _migrationProfileId(Uuid uuid, SpaceId space) =>
    uuid.v5(_migrationNamespace, '$_migrationName:${space.value}');

/// Stable id of the profile that carries a migrated legacy MiMo key.
///
/// Retries and later app versions reuse this id, so a half-finished migration
/// can never leave two MiMo profiles behind.
String migrationProfileId(SpaceId space) =>
    _migrationProfileId(const Uuid(), space);

/// Moves the retired `mimo_api_key:<spaceId>` value into the provider world.
///
/// The legacy key becomes an OpenAI-compatible MiMo profile plus a separate
/// voice key, so the text layer can later switch providers while voice keeps
/// working. Every step is re-entrant: a failure anywhere leaves the legacy key
/// and the completion marker untouched, and the next start retries with the
/// same profile id.
class LlmProviderMigration {
  LlmProviderMigration({
    required AppDatabase db,
    required this._repository,
    required this._llmKeys,
    required this._voiceKeys,
    required this._secure,
    Uuid? uuid,
  }) : _database = db,
       _uuid = uuid ?? const Uuid();

  static const String markerPrefix = legacyMimoMigrationMarkerPrefix;

  /// Display name of the migrated profile.
  static const String migratedDisplayName = 'MiMo（迁移）';

  static String markerKey(SpaceId space) => '$markerPrefix:${space.value}';

  /// Secure storage key the retired text clients wrote.
  static String legacyStorageKey(SpaceId space) =>
      'mimo_api_key:${space.value}';

  final AppDatabase _database;
  final LlmProviderRepository _repository;
  final LlmProviderKeyStore _llmKeys;
  final MimoKeyStore _voiceKeys;
  final SecureValueStore _secure;
  final Uuid _uuid;

  Future<void> run(SpaceId space) async {
    if (await _markerExists(space)) {
      return;
    }

    final legacyKey = await _readLegacyKey(space);
    if (legacyKey == null) {
      // Nothing to migrate. The marker still records that this space was
      // inspected, so the legacy key is never read again.
      await _writeMarker(space);
      return;
    }

    final profileId = _migrationProfileId(_uuid, space);
    await _ensureProfile(space, profileId);
    await _llmKeys.write(space, profileId, legacyKey);
    await _ensureVoiceKey(space, legacyKey);
    await _ensureActiveProfile(space, profileId);

    // Only a completed migration clears the legacy key, so a partial failure
    // keeps the old value readable for the next attempt.
    await _writeMarker(space);
    await _deleteLegacyKey(space);
  }

  Future<bool> _markerExists(SpaceId space) async {
    final row = await (_database.select(
      _database.syncState,
    )..where((table) => table.key.equals(markerKey(space)))).getSingleOrNull();
    return row != null;
  }

  Future<void> _writeMarker(SpaceId space) async {
    await _database
        .into(_database.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: markerKey(space),
            value: const Value('done'),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  Future<String?> _readLegacyKey(SpaceId space) async {
    final stored = await _secure.read(legacyStorageKey(space));
    final trimmed = stored?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _ensureProfile(SpaceId space, String profileId) async {
    final existing = await _repository.findProfile(space, profileId);
    if (existing != null) {
      return;
    }

    await _repository.createProfile(
      space,
      LlmProfileInput(
        displayName: await _displayName(space, profileId),
        protocol: LlmProtocol.openAiChatCompletions,
        baseUrl: mimoServiceBaseUrl,
        endpointPath: 'chat/completions',
        modelId: mimoLegacyModel,
        authHeaderName: 'Authorization',
        authValueTemplate: 'Bearer {{apiKey}}',
      ),
      id: profileId,
    );
  }

  /// Keeps the default name unless it is taken, then appends a deterministic
  /// slice of the profile id so the repository's unique-name rule holds.
  Future<String> _displayName(SpaceId space, String profileId) async {
    final taken = {
      for (final profile in await _repository.listProfiles(space))
        _displayNameKey(profile.displayName),
    };
    for (final length in const [0, 8, 12, 16, 20, 24, 30]) {
      final suffix = length == 0 ? '' : ' ${profileId.substring(0, length)}';
      final candidate = '$migratedDisplayName$suffix';
      if (!taken.contains(_displayNameKey(candidate))) {
        return candidate;
      }
    }
    throw ArgumentError.value(
      migratedDisplayName,
      'displayName',
      'no free migrated display name for this space',
    );
  }

  Future<void> _ensureVoiceKey(SpaceId space, String apiKey) async {
    final existing = await _voiceKeys.read(space);
    if (existing != null && existing.trim().isNotEmpty) {
      return;
    }
    await _voiceKeys.write(space, apiKey);
  }

  Future<void> _ensureActiveProfile(SpaceId space, String profileId) async {
    if (await _repository.activeProfile(space) != null) {
      return;
    }
    await _repository.setActiveProfile(space, profileId);
  }

  /// The legacy value is never read again once the marker exists, so a failed
  /// delete is dead weight rather than a migration failure.
  Future<void> _deleteLegacyKey(SpaceId space) async {
    try {
      await _secure.delete(legacyStorageKey(space));
    } catch (_) {
      // Both new records are already written; keep the completed migration.
    }
  }

  String _displayNameKey(String displayName) =>
      displayName.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();
}
