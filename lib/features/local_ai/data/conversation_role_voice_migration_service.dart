import 'package:drift/drift.dart' as drift;

import '../../../core/db/app_database.dart' as app_db;
import '../domain/conversation_role_audio_direction.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/voice_preset_catalog.dart';
import 'local_ai_file_store.dart';

class ConversationRoleVoiceMigrationService {
  ConversationRoleVoiceMigrationService({
    required this._database,
    required this._files,
    DateTime Function()? clock,
    this._onError,
  }) : _clock = clock ?? (() => DateTime.now().toUtc());

  static const String migrationKey = 'conversation_roles.voice_split.v1';
  static const String diagnosticSource = 'conversation-role-voice-migration';
  static const String profileIdPrefix = 'legacy-role-voice:';
  static const String _unassignedSourceKind = 'unassigned';

  final app_db.AppDatabase _database;
  final LocalAiFileStore _files;
  final DateTime Function() _clock;
  final void Function(Object error, StackTrace stackTrace, String source)?
  _onError;

  Future<void> run(SpaceId space) async {
    if (space != SpaceId.guest()) {
      throw ArgumentError.value(
        space,
        'space',
        'voice migration only supports the guest space',
      );
    }
    if (await _isComplete()) {
      return;
    }

    Object? firstError;
    StackTrace? firstStackTrace;
    await _database.transaction(() async {
      if (await _isComplete()) {
        return;
      }

      final migratedVoiceIds = <String, String>{};
      final failedRoleIds = <String>{};
      final roles = await (_database.select(
        _database.conversationRoles,
      )..where((table) => table.spaceId.equals(space.value))).get();
      for (final role in roles) {
        if (role.sourceKind == _unassignedSourceKind) {
          continue;
        }
        try {
          migratedVoiceIds[role.id] = await _migrateRole(role, space);
        } catch (error, stackTrace) {
          failedRoleIds.add(role.id);
          _recordDiagnostic(error, stackTrace);
          firstError ??= error;
          firstStackTrace ??= stackTrace;
        }
      }

      await _repairDefaultVoice(space, migratedVoiceIds, failedRoleIds);
      if (failedRoleIds.isEmpty) {
        await _database
            .into(_database.syncState)
            .insert(
              app_db.SyncStateCompanion.insert(
                key: migrationKey,
                value: drift.Value('true'),
                updatedAt: drift.Value(_clock().toUtc()),
              ),
              mode: drift.InsertMode.insertOrIgnore,
            );
      }
    });
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }

  Future<bool> _isComplete() async {
    final row = await (_database.select(
      _database.syncState,
    )..where((table) => table.key.equals(migrationKey))).getSingleOrNull();
    return row != null;
  }

  Future<String> _migrateRole(
    app_db.ConversationRole role,
    SpaceId space,
  ) async {
    final sourceKind = _parseSourceKind(role.sourceKind);
    final canonicalSource = await _validateSource(role, space, sourceKind);
    final pace = VoicePace.tryParse(role.pace);
    if (pace == null) {
      throw ArgumentError.value(role.pace, 'pace', 'invalid voice pace');
    }
    if (!role.playbackRate.isFinite || role.playbackRate <= 0) {
      throw ArgumentError.value(
        role.playbackRate,
        'playbackRate',
        'playback rate must be positive',
      );
    }
    final roleName = role.name.trim();
    if (roleName.isEmpty) {
      throw ArgumentError.value(role.name, 'name', 'voice name is empty');
    }

    final profileId = '$profileIdPrefix${role.id}';
    final existing = await (_database.select(
      _database.voiceProfiles,
    )..where((table) => table.id.equals(profileId))).getSingleOrNull();
    if (existing != null && existing.spaceId != space.value) {
      throw StateError('stable voice profile id belongs to another space');
    }

    final style = VoiceStyle(
      playbackRate: role.playbackRate,
      pace: pace,
      emotion: role.emotion,
      accent: role.accent,
      role: role.role,
      customInstruction: role.customInstruction,
    );
    final now = _clock().toUtc();
    await _database
        .into(_database.voiceProfiles)
        .insertOnConflictUpdate(
          app_db.VoiceProfilesCompanion.insert(
            id: profileId,
            spaceId: space.value,
            name: '$roleName的声音',
            sourceKind: sourceKind.name,
            presetVoiceId: drift.Value(canonicalSource.presetVoiceId),
            designPrompt: drift.Value(canonicalSource.designPrompt),
            sampleAssetId: drift.Value(canonicalSource.sampleAssetId),
            playbackRate: style.playbackRate,
            pace: drift.Value(style.pace.name),
            emotion: style.emotion,
            accent: style.accent,
            role: drift.Value(style.role),
            customInstruction: legacyAudioDirectionFrom(
              directorPrompt: role.directorPrompt,
              style: style,
            ),
            createdAt: existing?.createdAt.toUtc() ?? role.createdAt.toUtc(),
            updatedAt: now,
          ),
        );
    return profileId;
  }

  VoiceSourceKind _parseSourceKind(String value) {
    for (final sourceKind in VoiceSourceKind.values) {
      if (sourceKind.name == value) {
        return sourceKind;
      }
    }
    throw ArgumentError.value(value, 'sourceKind', 'unknown voice source');
  }

  Future<({String? presetVoiceId, String? designPrompt, String? sampleAssetId})>
  _validateSource(
    app_db.ConversationRole role,
    SpaceId space,
    VoiceSourceKind sourceKind,
  ) async {
    switch (sourceKind) {
      case VoiceSourceKind.presetCopy:
        final presetVoiceId = role.presetVoiceId?.trim();
        if (_findPreset(presetVoiceId) == null) {
          throw ArgumentError.value(
            role.presetVoiceId,
            'presetVoiceId',
            'unknown system voice preset',
          );
        }
        return (
          presetVoiceId: presetVoiceId,
          designPrompt: null,
          sampleAssetId: null,
        );
      case VoiceSourceKind.design:
        final designPrompt = role.designPrompt?.trim() ?? '';
        if (designPrompt.isEmpty) {
          throw ArgumentError.value(
            role.designPrompt,
            'designPrompt',
            'design prompt is empty',
          );
        }
        return (
          presetVoiceId: null,
          designPrompt: designPrompt,
          sampleAssetId: null,
        );
      case VoiceSourceKind.clone:
        final sampleAssetId = role.sampleAssetId?.trim() ?? '';
        final asset = sampleAssetId.isEmpty
            ? null
            : await (_database.select(_database.voiceAssets)..where(
                    (table) =>
                        table.id.equals(sampleAssetId) &
                        table.spaceId.equals(space.value),
                  ))
                  .getSingleOrNull();
        if (asset == null) {
          throw ArgumentError.value(
            role.sampleAssetId,
            'sampleAssetId',
            'clone sample does not belong to this space',
          );
        }
        if (await _files.resolveRelative(asset.relativePath) == null) {
          throw ArgumentError.value(
            role.sampleAssetId,
            'sampleAssetId',
            'clone sample file is missing',
          );
        }
        return (
          presetVoiceId: null,
          designPrompt: null,
          sampleAssetId: sampleAssetId,
        );
    }
  }

  Future<void> _repairDefaultVoice(
    SpaceId space,
    Map<String, String> migratedVoiceIds,
    Set<String> failedRoleIds,
  ) async {
    final setting = await (_database.select(
      _database.voiceSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();

    VoiceSelectionKind? selectionKind;
    if (setting != null) {
      for (final kind in VoiceSelectionKind.values) {
        if (kind.name == setting.enabledKind) {
          selectionKind = kind;
          break;
        }
      }
      if (selectionKind == null) {
        _recordDiagnostic(
          ArgumentError.value(
            setting.enabledKind,
            'enabledKind',
            'unknown voice selection kind',
          ),
          StackTrace.current,
        );
      }
    }

    if (setting != null && selectionKind != null) {
      switch (selectionKind) {
        case VoiceSelectionKind.preset:
          if (_findPreset(setting.enabledPresetVoiceId) != null) {
            return;
          }
        case VoiceSelectionKind.custom:
          final selectedProfileId = setting.enabledProfileId;
          if (selectedProfileId != null) {
            final migratedProfileId = migratedVoiceIds[selectedProfileId];
            if (migratedProfileId != null &&
                await _usableProfile(space, migratedProfileId)) {
              await _writeCustomSelection(space, migratedProfileId);
              return;
            }
            if (!failedRoleIds.contains(selectedProfileId) &&
                await _usableProfile(space, selectedProfileId)) {
              return;
            }
          }
      }
    }

    final roleSetting = await (_database.select(
      _database.conversationRoleSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
    final defaultRoleId = roleSetting?.defaultRoleId;
    final migratedDefaultId = defaultRoleId == null
        ? null
        : migratedVoiceIds[defaultRoleId];
    if (migratedDefaultId != null &&
        await _usableProfile(space, migratedDefaultId)) {
      await _writeCustomSelection(space, migratedDefaultId);
      return;
    }
    await _writePresetSelection(space, defaultSystemVoiceId);
  }

  Future<bool> _usableProfile(SpaceId space, String profileId) async {
    final row =
        await (_database.select(_database.voiceProfiles)..where(
              (table) =>
                  table.id.equals(profileId) &
                  table.spaceId.equals(space.value),
            ))
            .getSingleOrNull();
    if (row == null ||
        !row.playbackRate.isFinite ||
        row.playbackRate <= 0 ||
        VoicePace.tryParse(row.pace) == null) {
      return false;
    }
    final sourceKind = VoiceSourceKind.values
        .where((kind) => kind.name == row.sourceKind)
        .firstOrNull;
    if (sourceKind == null) {
      return false;
    }
    switch (sourceKind) {
      case VoiceSourceKind.presetCopy:
        return _findPreset(row.presetVoiceId) != null;
      case VoiceSourceKind.design:
        return row.designPrompt?.trim().isNotEmpty ?? false;
      case VoiceSourceKind.clone:
        final sampleAssetId = row.sampleAssetId?.trim();
        if (sampleAssetId == null || sampleAssetId.isEmpty) {
          return false;
        }
        final asset =
            await (_database.select(_database.voiceAssets)..where(
                  (table) =>
                      table.id.equals(sampleAssetId) &
                      table.spaceId.equals(space.value),
                ))
                .getSingleOrNull();
        return asset != null &&
            await _files.resolveRelative(asset.relativePath) != null;
    }
  }

  Future<void> _writePresetSelection(
    SpaceId space,
    String presetVoiceId,
  ) async {
    await _database
        .into(_database.voiceSettings)
        .insertOnConflictUpdate(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: space.value,
            enabledKind: VoiceSelectionKind.preset.name,
            enabledPresetVoiceId: drift.Value(presetVoiceId),
            enabledProfileId: const drift.Value(null),
            updatedAt: _clock().toUtc(),
          ),
        );
  }

  Future<void> _writeCustomSelection(SpaceId space, String profileId) async {
    await _database
        .into(_database.voiceSettings)
        .insertOnConflictUpdate(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: space.value,
            enabledKind: VoiceSelectionKind.custom.name,
            enabledPresetVoiceId: const drift.Value(null),
            enabledProfileId: drift.Value(profileId),
            updatedAt: _clock().toUtc(),
          ),
        );
  }

  SystemVoicePreset? _findPreset(String? presetVoiceId) {
    for (final preset in systemVoicePresets) {
      if (preset.providerVoiceId == presetVoiceId) {
        return preset;
      }
    }
    return null;
  }

  void _recordDiagnostic(Object error, StackTrace stackTrace) {
    _onError?.call(error, stackTrace, diagnosticSource);
  }
}
