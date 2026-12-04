import 'package:drift/drift.dart' as drift;
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart' as app_db;
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/voice_preset_catalog.dart';

class VoiceSelection {
  const VoiceSelection.preset(this.presetVoiceId)
    : kind = VoiceSelectionKind.preset,
      profileId = null;

  const VoiceSelection.custom(this.profileId)
    : kind = VoiceSelectionKind.custom,
      presetVoiceId = null;

  final VoiceSelectionKind kind;
  final String? presetVoiceId;
  final String? profileId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VoiceSelection &&
          other.kind == kind &&
          other.presetVoiceId == presetVoiceId &&
          other.profileId == profileId;

  @override
  int get hashCode => Object.hash(kind, presetVoiceId, profileId);

  @override
  String toString() =>
      'VoiceSelection(kind: $kind, presetVoiceId: $presetVoiceId, '
      'profileId: $profileId)';
}

class VoiceDeletionResult {
  const VoiceDeletionResult({this.orphanedSampleAssetId});

  final String? orphanedSampleAssetId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VoiceDeletionResult &&
          other.orphanedSampleAssetId == orphanedSampleAssetId;

  @override
  int get hashCode => orphanedSampleAssetId.hashCode;
}

class VoicePreferenceProfileInput {
  const VoicePreferenceProfileInput({
    required this.clientId,
    required this.name,
    required this.sourceKind,
    required this.style,
    this.presetVoiceId,
    this.designPrompt,
    this.sampleAssetId,
  });

  final String clientId;
  final String name;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final String? designPrompt;
  final String? sampleAssetId;
  final VoiceStyle style;
}

class LocalVoiceRepository {
  LocalVoiceRepository(this._database, {Uuid? uuid, DateTime Function()? clock})
    : _uuid = uuid ?? Uuid(),
      _clock = clock ?? (() => DateTime.now().toUtc());

  final app_db.AppDatabase _database;
  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<List<VoiceProfile>> listProfiles(SpaceId space) async {
    final rows =
        await (_database.select(_database.voiceProfiles)
              ..where((table) => table.spaceId.equals(space.value))
              ..orderBy([
                (table) => drift.OrderingTerm(
                  expression: table.updatedAt,
                  mode: drift.OrderingMode.desc,
                ),
                (table) => drift.OrderingTerm(expression: table.id),
              ]))
            .get();
    return rows
        .map((row) => _profileFromRow(row, space))
        .toList(growable: false);
  }

  Future<VoiceProfile?> getProfile(SpaceId space, String profileId) async {
    final row = await _findProfileRow(space, profileId);
    return row == null ? null : _profileFromRow(row, space);
  }

  Future<VoiceSelection> getSelection(SpaceId space) {
    return _database.transaction(() async {
      final row = await _ensureSelectionRow(space);
      return _selectionFromRow(row);
    });
  }

  Future<void> ensureDefaultSelection(SpaceId space) {
    return _database.transaction(() async {
      final row = await _ensureSelectionRow(space);
      final valid = switch (row.enabledKind) {
        'preset' => _findPreset(row.enabledPresetVoiceId) != null,
        'custom' =>
          row.enabledProfileId != null &&
              await _findProfileRow(space, row.enabledProfileId!) != null,
        _ => false,
      };
      if (!valid) {
        await _writePresetSelection(space, defaultSystemVoiceId);
      }
    });
  }

  Future<VoiceSnapshot> resolveEnabledSnapshot(SpaceId space) {
    return _database.transaction(() async {
      final setting = await _ensureSelectionRow(space);
      final selection = _selectionFromRow(setting);

      if (selection.kind == VoiceSelectionKind.preset) {
        final preset = _findPreset(selection.presetVoiceId);
        if (preset != null) {
          return _snapshotFromPreset(
            preset,
            await _readPresetStyle(space, preset.providerVoiceId),
          );
        }
        await _writePresetSelection(space, defaultSystemVoiceId);
        return _snapshotFromPreset(_findPreset(defaultSystemVoiceId)!, null);
      }

      final profile = await _findProfileRow(space, selection.profileId!);
      if (profile == null) {
        await _writePresetSelection(space, defaultSystemVoiceId);
        return _snapshotFromPreset(_findPreset(defaultSystemVoiceId)!, null);
      }
      return _snapshotFromProfile(space, profile);
    });
  }

  Future<VoiceSnapshot> resolveSelection(
    SpaceId space,
    VoiceSelection selection,
  ) async {
    switch (selection.kind) {
      case VoiceSelectionKind.preset:
        final preset = _findPreset(selection.presetVoiceId);
        if (preset == null) {
          throw ArgumentError.value(
            selection.presetVoiceId,
            'selection',
            'unknown system voice preset',
          );
        }
        return _snapshotFromPreset(
          preset,
          await _readPresetStyle(space, preset.providerVoiceId),
        );
      case VoiceSelectionKind.custom:
        final profileId = selection.profileId;
        if (profileId == null) {
          throw ArgumentError.value(
            selection,
            'selection',
            'custom voice selection requires a profile id',
          );
        }
        final profile = await _findProfileRow(space, profileId);
        if (profile == null) {
          throw ArgumentError.value(
            profileId,
            'selection',
            'voice profile does not belong to this space',
          );
        }
        return _snapshotFromProfile(space, profile);
    }
  }

  Future<VoiceProfile> createProfile({
    required SpaceId space,
    required String name,
    required VoiceSourceKind sourceKind,
    String? presetVoiceId,
    String? designPrompt,
    String? sampleAssetId,
    required VoiceStyle style,
  }) {
    return _database.transaction(() async {
      final canonical = await _validateProfileSource(
        space: space,
        sourceKind: sourceKind,
        presetVoiceId: presetVoiceId,
        designPrompt: designPrompt,
        sampleAssetId: sampleAssetId,
      );
      final now = _clock();
      return _insertProfile(
        space: space,
        name: name,
        sourceKind: sourceKind,
        presetVoiceId: canonical.presetVoiceId,
        designPrompt: canonical.designPrompt,
        sampleAssetId: canonical.sampleAssetId,
        style: style,
        now: now,
      );
    });
  }

  Future<VoiceProfile> createProfileFromImport({
    required SpaceId space,
    required String name,
    required VoiceSourceKind sourceKind,
    String? presetVoiceId,
    String? designPrompt,
    String? sampleAssetId,
    required VoiceStyle style,
  }) async {
    final canonical = await _validateProfileSource(
      space: space,
      sourceKind: sourceKind,
      presetVoiceId: presetVoiceId,
      designPrompt: designPrompt,
      sampleAssetId: sampleAssetId,
    );
    return _insertProfile(
      space: space,
      name: name,
      sourceKind: sourceKind,
      presetVoiceId: canonical.presetVoiceId,
      designPrompt: canonical.designPrompt,
      sampleAssetId: canonical.sampleAssetId,
      style: style,
      now: _clock(),
    );
  }

  Future<VoiceProfile> updateProfile({
    required SpaceId space,
    required String profileId,
    required String name,
    required VoiceStyle style,
  }) {
    return _database.transaction(() async {
      final existing = await _findProfileRow(space, profileId);
      if (existing == null) {
        throw ArgumentError.value(
          profileId,
          'profileId',
          'voice profile does not belong to this space',
        );
      }
      final normalizedName = _validateName(name);
      final now = _clock();
      await (_database.update(_database.voiceProfiles)..where(
            (table) =>
                table.id.equals(profileId) & table.spaceId.equals(space.value),
          ))
          .write(
            app_db.VoiceProfilesCompanion(
              name: drift.Value(normalizedName),
              playbackRate: drift.Value(style.playbackRate),
              pace: drift.Value(style.pace.name),
              role: drift.Value(style.role),
              emotion: drift.Value(style.emotion),
              accent: drift.Value(style.accent),
              customInstruction: drift.Value(style.customInstruction),
              updatedAt: drift.Value(now),
            ),
          );
      final updated = await _findProfileRow(space, profileId);
      return _profileFromRow(updated!, space);
    });
  }

  Future<VoiceProfile> replaceProfileFromImport({
    required SpaceId space,
    required String profileId,
    required String name,
    required VoiceSourceKind sourceKind,
    String? presetVoiceId,
    String? designPrompt,
    String? sampleAssetId,
    required VoiceStyle style,
  }) async {
    final existing = await _findProfileRow(space, profileId);
    if (existing == null) {
      throw ArgumentError.value(
        profileId,
        'profileId',
        'voice profile does not belong to this space',
      );
    }
    final canonical = await _validateProfileSource(
      space: space,
      sourceKind: sourceKind,
      presetVoiceId: presetVoiceId,
      designPrompt: designPrompt,
      sampleAssetId: sampleAssetId,
    );
    final now = _clock();
    await (_database.update(_database.voiceProfiles)..where(
          (table) =>
              table.id.equals(profileId) & table.spaceId.equals(space.value),
        ))
        .write(
          app_db.VoiceProfilesCompanion(
            name: drift.Value(_validateName(name)),
            sourceKind: drift.Value(sourceKind.name),
            presetVoiceId: drift.Value(canonical.presetVoiceId),
            designPrompt: drift.Value(canonical.designPrompt),
            sampleAssetId: drift.Value(canonical.sampleAssetId),
            playbackRate: drift.Value(style.playbackRate),
            pace: drift.Value(style.pace.name),
            role: drift.Value(style.role),
            emotion: drift.Value(style.emotion),
            accent: drift.Value(style.accent),
            customInstruction: drift.Value(style.customInstruction),
            updatedAt: drift.Value(now),
          ),
        );
    final updated = await _findProfileRow(space, profileId);
    return _profileFromRow(updated!, space);
  }

  /// Every system preset the user has customized in [space], keyed by preset
  /// voice id. Presets missing from the map are at their factory default.
  Future<Map<String, VoiceStyle>> listPresetStyles(SpaceId space) async {
    final rows = await (_database.select(
      _database.voicePresetSettings,
    )..where((table) => table.spaceId.equals(space.value))).get();
    return {
      for (final row in rows)
        row.presetVoiceId: VoiceStyle(
          playbackRate: row.playbackRate,
          pace: VoicePace.fromJson(row.pace),
          role: row.role,
          emotion: row.emotion,
          accent: row.accent,
          customInstruction: row.customInstruction,
        ),
    };
  }

  /// The saved customization for one preset, or null when it is untouched.
  Future<VoiceStyle?> getPresetStyle(SpaceId space, String presetVoiceId) {
    return _readPresetStyle(space, presetVoiceId);
  }

  /// Edits a system preset in place: no copy is created, the style is stored
  /// against the preset for this space and read by every future snapshot.
  Future<void> savePresetStyle({
    required SpaceId space,
    required String presetVoiceId,
    required VoiceStyle style,
  }) {
    return _database.transaction(
      () => _writePresetStyle(
        space: space,
        presetVoiceId: presetVoiceId,
        style: style,
      ),
    );
  }

  Future<void> _writePresetStyle({
    required SpaceId space,
    required String presetVoiceId,
    required VoiceStyle style,
  }) async {
    if (_findPreset(presetVoiceId) == null) {
      throw ArgumentError.value(
        presetVoiceId,
        'presetVoiceId',
        'unknown system voice preset',
      );
    }
    await (_database.into(_database.voicePresetSettings))
        .insertOnConflictUpdate(
          app_db.VoicePresetSettingsCompanion.insert(
            spaceId: space.value,
            presetVoiceId: presetVoiceId,
            playbackRate: style.playbackRate,
            pace: drift.Value(style.pace.name),
            role: drift.Value(style.role),
            emotion: style.emotion,
            accent: style.accent,
            customInstruction: style.customInstruction,
            updatedAt: _clock(),
          ),
        );
  }

  /// 恢复默认：deleting the row is the source of truth for "factory preset",
  /// so a restored voice cannot drift from the catalogue definition.
  Future<void> resetPresetStyle(SpaceId space, String presetVoiceId) {
    return (_database.delete(_database.voicePresetSettings)..where(
          (table) =>
              table.spaceId.equals(space.value) &
              table.presetVoiceId.equals(presetVoiceId),
        ))
        .go();
  }

  /// Replaces every persisted voice preference for [space] in one database
  /// transaction. Clone asset metadata is inserted before profiles so source
  /// validation can resolve it, then preset overrides and the enabled target
  /// are written before the transaction commits.
  Future<Map<String, String>> replaceAllPreferences({
    required SpaceId space,
    required List<VoicePreferenceProfileInput> profiles,
    required List<VoiceAsset> assets,
    required List<VoicePresetOverride> presetOverrides,
    required VoiceEnabledTarget enabled,
  }) {
    return _database.transaction(() async {
      for (final asset in assets) {
        if (asset.spaceId != space) {
          throw ArgumentError.value(
            asset.id,
            'assets',
            'voice asset does not belong to this space',
          );
        }
      }
      for (final override in presetOverrides) {
        if (_findPreset(override.presetVoiceId) == null) {
          throw ArgumentError.value(
            override.presetVoiceId,
            'presetOverrides',
            'unknown system voice preset',
          );
        }
      }

      await (_database.delete(
        _database.voiceProfiles,
      )..where((table) => table.spaceId.equals(space.value))).go();
      await (_database.delete(
        _database.voicePresetSettings,
      )..where((table) => table.spaceId.equals(space.value))).go();
      await (_database.delete(
        _database.voiceSettings,
      )..where((table) => table.spaceId.equals(space.value))).go();
      await (_database.delete(
        _database.voiceAssets,
      )..where((table) => table.spaceId.equals(space.value))).go();

      for (final asset in assets) {
        await _database
            .into(_database.voiceAssets)
            .insert(
              app_db.VoiceAssetsCompanion.insert(
                id: asset.id,
                spaceId: space.value,
                kind: 'cloneSample',
                relativePath: asset.relativePath,
                mimeType: asset.mimeType,
                sha256: asset.sha256,
                byteSize: asset.byteSize,
                createdAt: asset.createdAt,
              ),
            );
      }

      final profileIds = <String, String>{};
      for (final input in profiles) {
        final created = await _insertProfile(
          space: space,
          name: input.name,
          sourceKind: input.sourceKind,
          presetVoiceId: input.presetVoiceId,
          designPrompt: input.designPrompt,
          sampleAssetId: input.sampleAssetId,
          style: input.style,
          now: _clock(),
        );
        profileIds[input.clientId] = created.id;
      }

      for (final override in presetOverrides) {
        await _writePresetStyle(
          space: space,
          presetVoiceId: override.presetVoiceId,
          style: override.style,
        );
      }

      await applyEnabledTarget(
        space: space,
        target: enabled,
        profileIdsByClientId: profileIds,
      );
      return profileIds;
    });
  }

  /// Resolves the file-level enabled target against imported profile ids.
  ///
  /// A skipped enabled custom voice has no mapping and must abort the caller's
  /// surrounding transaction rather than silently changing the selection.
  Future<void> applyEnabledTarget({
    required SpaceId space,
    required VoiceEnabledTarget target,
    required Map<String, String> profileIdsByClientId,
  }) async {
    switch (target.kind) {
      case VoiceSelectionKind.custom:
        final clientId = target.profileClientId;
        final profileId = clientId == null
            ? null
            : profileIdsByClientId[clientId];
        if (profileId == null ||
            await _findProfileRow(space, profileId) == null) {
          throw const VoiceConfigException(
            'enabledTargetNotFound',
            '启用的自定义音色未能导入，已回滚本次导入',
          );
        }
        await _writeCustomSelection(space, profileId);
      case VoiceSelectionKind.preset:
        final presetVoiceId = target.presetVoiceId;
        if (presetVoiceId == null || _findPreset(presetVoiceId) == null) {
          throw const VoiceConfigException(
            'enabledTargetNotFound',
            '启用的系统预设不存在，已回滚本次导入',
          );
        }
        await _writePresetSelection(space, presetVoiceId);
    }
  }

  Future<VoiceStyle?> _readPresetStyle(
    SpaceId space,
    String presetVoiceId,
  ) async {
    final row =
        await (_database.select(_database.voicePresetSettings)..where(
              (table) =>
                  table.spaceId.equals(space.value) &
                  table.presetVoiceId.equals(presetVoiceId),
            ))
            .getSingleOrNull();
    if (row == null) {
      return null;
    }
    return VoiceStyle(
      playbackRate: row.playbackRate,
      pace: VoicePace.fromJson(row.pace),
      role: row.role,
      emotion: row.emotion,
      accent: row.accent,
      customInstruction: row.customInstruction,
    );
  }

  Future<void> enablePreset(SpaceId space, String presetVoiceId) async {
    if (_findPreset(presetVoiceId) == null) {
      throw ArgumentError.value(
        presetVoiceId,
        'presetVoiceId',
        'unknown system voice preset',
      );
    }
    await _database.transaction(
      () => _writePresetSelection(space, presetVoiceId),
    );
  }

  Future<void> enableProfile(SpaceId space, String profileId) {
    return _database.transaction(() async {
      final profile = await _findProfileRow(space, profileId);
      if (profile == null) {
        throw ArgumentError.value(
          profileId,
          'profileId',
          'voice profile does not belong to this space',
        );
      }
      await _writeCustomSelection(space, profile.id);
    });
  }

  Future<VoiceDeletionResult> deleteProfile(SpaceId space, String profileId) {
    return _database.transaction(() async {
      final profile = await _findProfileRow(space, profileId);
      if (profile == null) {
        throw ArgumentError.value(
          profileId,
          'profileId',
          'voice profile does not belong to this space',
        );
      }
      final sampleAssetId = profile.sampleAssetId;
      await (_database.delete(_database.voiceProfiles)..where(
            (table) =>
                table.id.equals(profileId) & table.spaceId.equals(space.value),
          ))
          .go();

      final selection = _selectionFromRow(await _ensureSelectionRow(space));
      if (selection.kind == VoiceSelectionKind.custom &&
          selection.profileId == profileId) {
        await _writePresetSelection(space, defaultSystemVoiceId);
      }

      if (sampleAssetId == null) {
        return const VoiceDeletionResult();
      }
      final asset = await _findAssetRow(space, sampleAssetId);
      if (asset == null) {
        return const VoiceDeletionResult();
      }
      final profileReference = await _hasProfileReference(space, sampleAssetId);
      final sessionReference = await _hasSessionReference(space, sampleAssetId);
      final roleReference = await _hasRoleReference(space, sampleAssetId);
      return VoiceDeletionResult(
        orphanedSampleAssetId:
            !profileReference && !sessionReference && !roleReference
            ? sampleAssetId
            : null,
      );
    });
  }

  Future<({String? presetVoiceId, String? designPrompt, String? sampleAssetId})>
  _validateProfileSource({
    required SpaceId space,
    required VoiceSourceKind sourceKind,
    required String? presetVoiceId,
    required String? designPrompt,
    required String? sampleAssetId,
  }) async {
    switch (sourceKind) {
      case VoiceSourceKind.presetCopy:
        if (_findPreset(presetVoiceId) == null) {
          throw ArgumentError.value(
            presetVoiceId,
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
        final normalizedPrompt = designPrompt?.trim() ?? '';
        if (normalizedPrompt.isEmpty) {
          throw ArgumentError.value(
            designPrompt,
            'designPrompt',
            'design prompt must not be empty',
          );
        }
        return (
          presetVoiceId: null,
          designPrompt: normalizedPrompt,
          sampleAssetId: null,
        );
      case VoiceSourceKind.clone:
        final normalizedAssetId = sampleAssetId?.trim() ?? '';
        if (normalizedAssetId.isEmpty ||
            await _findAssetRow(space, normalizedAssetId) == null) {
          throw ArgumentError.value(
            sampleAssetId,
            'sampleAssetId',
            'clone sample does not belong to this space',
          );
        }
        return (
          presetVoiceId: null,
          designPrompt: null,
          sampleAssetId: normalizedAssetId,
        );
    }
  }

  Future<VoiceProfile> _insertProfile({
    required SpaceId space,
    required String name,
    required VoiceSourceKind sourceKind,
    required String? presetVoiceId,
    required String? designPrompt,
    required String? sampleAssetId,
    required VoiceStyle style,
    required DateTime now,
  }) async {
    final id = _uuid.v4();
    await _database
        .into(_database.voiceProfiles)
        .insert(
          app_db.VoiceProfilesCompanion.insert(
            id: id,
            spaceId: space.value,
            name: _validateName(name),
            sourceKind: sourceKind.name,
            presetVoiceId: drift.Value(presetVoiceId),
            designPrompt: drift.Value(designPrompt),
            sampleAssetId: drift.Value(sampleAssetId),
            playbackRate: style.playbackRate,
            pace: drift.Value(style.pace.name),
            role: drift.Value(style.role),
            emotion: style.emotion,
            accent: style.accent,
            customInstruction: style.customInstruction,
            createdAt: now,
            updatedAt: now,
          ),
        );
    return VoiceProfile(
      id: id,
      spaceId: space,
      name: _validateName(name),
      sourceKind: sourceKind,
      presetVoiceId: presetVoiceId,
      designPrompt: designPrompt,
      sampleAssetId: sampleAssetId,
      style: style,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<app_db.VoiceSetting> _ensureSelectionRow(SpaceId space) async {
    final existing = await (_database.select(
      _database.voiceSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
    if (existing != null) {
      return existing;
    }
    final now = _clock();
    await _database
        .into(_database.voiceSettings)
        .insert(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: space.value,
            enabledKind: VoiceSelectionKind.preset.name,
            enabledPresetVoiceId: const drift.Value(defaultSystemVoiceId),
            enabledProfileId: const drift.Value(null),
            updatedAt: now,
          ),
          mode: drift.InsertMode.insertOrIgnore,
        );
    return (_database.select(
      _database.voiceSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingle();
  }

  Future<void> _writePresetSelection(
    SpaceId space,
    String presetVoiceId, {
    DateTime? updatedAt,
  }) async {
    await _database
        .into(_database.voiceSettings)
        .insertOnConflictUpdate(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: space.value,
            enabledKind: VoiceSelectionKind.preset.name,
            enabledPresetVoiceId: drift.Value(presetVoiceId),
            enabledProfileId: const drift.Value(null),
            updatedAt: updatedAt ?? _clock(),
          ),
        );
  }

  Future<void> _writeCustomSelection(
    SpaceId space,
    String profileId, {
    DateTime? updatedAt,
  }) async {
    await _database
        .into(_database.voiceSettings)
        .insertOnConflictUpdate(
          app_db.VoiceSettingsCompanion.insert(
            spaceId: space.value,
            enabledKind: VoiceSelectionKind.custom.name,
            enabledPresetVoiceId: const drift.Value(null),
            enabledProfileId: drift.Value(profileId),
            updatedAt: updatedAt ?? _clock(),
          ),
        );
  }

  Future<app_db.VoiceProfile?> _findProfileRow(
    SpaceId space,
    String profileId,
  ) {
    return (_database.select(_database.voiceProfiles)..where(
          (table) =>
              table.id.equals(profileId) & table.spaceId.equals(space.value),
        ))
        .getSingleOrNull();
  }

  Future<app_db.VoiceAsset?> _findAssetRow(SpaceId space, String assetId) {
    return (_database.select(_database.voiceAssets)..where(
          (table) =>
              table.id.equals(assetId) & table.spaceId.equals(space.value),
        ))
        .getSingleOrNull();
  }

  Future<bool> _hasProfileReference(SpaceId space, String assetId) async {
    final count = _database.voiceProfiles.id.count();
    final row =
        await (_database.selectOnly(_database.voiceProfiles)
              ..addColumns([count])
              ..where(
                _database.voiceProfiles.spaceId.equals(space.value) &
                    _database.voiceProfiles.sampleAssetId.equals(assetId),
              ))
            .getSingle();
    return (row.read(count) ?? 0) > 0;
  }

  Future<bool> _hasSessionReference(SpaceId space, String assetId) async {
    final count = _database.chatSessions.id.count();
    final row =
        await (_database.selectOnly(_database.chatSessions)
              ..addColumns([count])
              ..where(
                _database.chatSessions.spaceId.equals(space.value) &
                    _database.chatSessions.snapshotVoiceAssetId.equals(assetId),
              ))
            .getSingle();
    return (row.read(count) ?? 0) > 0;
  }

  Future<bool> _hasRoleReference(SpaceId space, String assetId) async {
    final count = _database.conversationRoles.id.count();
    final row =
        await (_database.selectOnly(_database.conversationRoles)
              ..addColumns([count])
              ..where(
                _database.conversationRoles.spaceId.equals(space.value) &
                    _database.conversationRoles.sampleAssetId.equals(assetId),
              ))
            .getSingle();
    return (row.read(count) ?? 0) > 0;
  }

  VoiceSnapshot _snapshotFromPreset(
    SystemVoicePreset preset,
    VoiceStyle? style,
  ) {
    return VoiceSnapshot(
      profileName: preset.name,
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: preset.providerVoiceId,
      style: style ?? const VoiceStyle(),
    );
  }

  Future<VoiceSnapshot> _snapshotFromProfile(
    SpaceId space,
    app_db.VoiceProfile row,
  ) async {
    String? sampleSha256;
    if (row.sourceKind == VoiceSourceKind.clone.name &&
        row.sampleAssetId != null) {
      sampleSha256 = (await _findAssetRow(space, row.sampleAssetId!))?.sha256;
    }
    return VoiceSnapshot(
      profileName: row.name,
      sourceKind: VoiceSourceKind.values.byName(row.sourceKind),
      presetVoiceId: row.presetVoiceId,
      designPrompt: row.designPrompt,
      sampleAssetId: row.sampleAssetId,
      sampleSha256: sampleSha256,
      style: _styleFromRow(row),
      instructionVersion: 1,
    );
  }

  VoiceProfile _profileFromRow(app_db.VoiceProfile row, SpaceId space) {
    return VoiceProfile(
      id: row.id,
      spaceId: space,
      name: row.name,
      sourceKind: VoiceSourceKind.values.byName(row.sourceKind),
      presetVoiceId: row.presetVoiceId,
      designPrompt: row.designPrompt,
      sampleAssetId: row.sampleAssetId,
      style: _styleFromRow(row),
      createdAt: row.createdAt,
      updatedAt: row.updatedAt,
    );
  }

  VoiceStyle _styleFromRow(app_db.VoiceProfile row) {
    return VoiceStyle(
      playbackRate: row.playbackRate,
      pace: VoicePace.fromJson(row.pace),
      role: row.role,
      emotion: row.emotion,
      accent: row.accent,
      customInstruction: row.customInstruction,
    );
  }

  VoiceSelection _selectionFromRow(app_db.VoiceSetting row) {
    final kind = VoiceSelectionKind.values.byName(row.enabledKind);
    switch (kind) {
      case VoiceSelectionKind.preset:
        return VoiceSelection.preset(
          row.enabledPresetVoiceId ?? defaultSystemVoiceId,
        );
      case VoiceSelectionKind.custom:
        final profileId = row.enabledProfileId;
        if (profileId == null) {
          return const VoiceSelection.preset(defaultSystemVoiceId);
        }
        return VoiceSelection.custom(profileId);
    }
  }

  SystemVoicePreset? _findPreset(String? presetVoiceId) {
    for (final preset in systemVoicePresets) {
      if (preset.providerVoiceId == presetVoiceId) {
        return preset;
      }
    }
    return null;
  }

  String _validateName(String name) {
    final normalized = name.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(name, 'name', 'voice name must not be empty');
    }
    return normalized;
  }
}
