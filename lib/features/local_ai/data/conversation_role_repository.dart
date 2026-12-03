import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart' as app_db;
import '../../../core/state/app_data_change.dart';
import '../domain/conversation_role.dart';
import '../domain/conversation_role_prompt_composer.dart';
import '../domain/conversation_style.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/voice_preset_catalog.dart';

/// The editable fields accepted when creating or updating a conversation role.
class ConversationRoleDraft {
  const ConversationRoleDraft({
    required this.name,
    required this.tagline,
    required this.templateId,
    required this.directorPrompt,
    required this.directorFields,
    required this.sourceKind,
    this.presetVoiceId,
    this.designPrompt,
    this.sampleAssetId,
    required this.style,
  });

  final String name;
  final String tagline;
  final String templateId;
  final String directorPrompt;
  final DirectorFields directorFields;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final String? designPrompt;
  final String? sampleAssetId;
  final VoiceStyle style;
}

/// The cleanup information produced by deleting a role.
class RoleDeletion {
  const RoleDeletion({
    required this.roleId,
    this.orphanedSampleAssetId,
    this.replacementDefaultRoleId,
  });

  final String roleId;
  final String? orphanedSampleAssetId;
  final String? replacementDefaultRoleId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is RoleDeletion &&
          other.roleId == roleId &&
          other.orphanedSampleAssetId == orphanedSampleAssetId &&
          other.replacementDefaultRoleId == replacementDefaultRoleId;

  @override
  int get hashCode =>
      Object.hash(roleId, orphanedSampleAssetId, replacementDefaultRoleId);

  @override
  String toString() =>
      'RoleDeletion(roleId: $roleId, '
      'orphanedSampleAssetId: $orphanedSampleAssetId, '
      'replacementDefaultRoleId: $replacementDefaultRoleId)';
}

class ConversationRoleRepository {
  ConversationRoleRepository(
    this._database, {
    Uuid? uuid,
    DateTime Function()? clock,
    this._composer = const RolePromptComposer(),
    AppDataChangeBus? bus,
  }) : _uuid = uuid ?? Uuid(),
       _clock = clock ?? (() => DateTime.now().toUtc()),
       _bus = bus ?? AppDataChangeBus.instance;

  static const String _defaultRoleName = '默认语伴';
  static const String _starterRoleName = '学习搭子';
  static const String _defaultTemplateId = 'patient_tutor';

  final app_db.AppDatabase _database;
  final Uuid _uuid;
  final DateTime Function() _clock;
  final RolePromptComposer _composer;
  final AppDataChangeBus _bus;

  Future<List<ConversationRole>> listRoles(SpaceId space) async {
    final rows =
        await (_database.select(_database.conversationRoles)
              ..where((table) => table.spaceId.equals(space.value))
              ..orderBy([
                (table) => drift.OrderingTerm(
                  expression: table.updatedAt,
                  mode: drift.OrderingMode.desc,
                ),
                (table) => drift.OrderingTerm(expression: table.id),
              ]))
            .get();
    return rows.map((row) => _roleFromRow(row, space)).toList(growable: false);
  }

  Future<ConversationRole?> getRole(SpaceId space, String roleId) async {
    final row = await _findRoleRow(space, roleId);
    return row == null ? null : _roleFromRow(row, space);
  }

  /// Reads the persisted default without repairing it.
  ///
  /// Call [ensureDefaultRole] when the caller needs a guaranteed usable role.
  Future<ConversationRole?> getDefaultRole(SpaceId space) async {
    final setting = await _findSettingRow(space);
    final roleId = setting?.defaultRoleId;
    if (roleId == null) {
      return null;
    }
    final row = await _findRoleRow(space, roleId);
    return row == null ? null : _roleFromRow(row, space);
  }

  Future<ConversationRole> createRole(
    SpaceId space,
    ConversationRoleDraft draft,
  ) {
    return _database.transaction(() async {
      final canonical = await _validateDraft(space, draft);
      final now = _clock();
      final role = await _insertRole(space, canonical, now);

      final setting = await _findSettingRow(space);
      if (setting == null || setting.defaultRoleId == null) {
        await _writeDefault(space, role.id, now);
      }
      return role;
    });
  }

  Future<ConversationRole> updateRole(
    SpaceId space,
    String roleId,
    ConversationRoleDraft draft,
  ) {
    return _database.transaction(() async {
      final existing = await _findRoleRow(space, roleId);
      if (existing == null) {
        throw ArgumentError.value(
          roleId,
          'roleId',
          'conversation role does not belong to this space',
        );
      }
      final canonical = await _validateDraft(space, draft);
      final now = _clock();
      final revision = existing.revision + 1;

      await (_database.update(_database.conversationRoles)..where(
            (table) =>
                table.id.equals(roleId) & table.spaceId.equals(space.value),
          ))
          .write(
            app_db.ConversationRolesCompanion(
              name: drift.Value(canonical.name),
              tagline: drift.Value(canonical.tagline),
              templateId: drift.Value(canonical.templateId),
              directorPrompt: drift.Value(canonical.directorPrompt),
              directorFieldsJson: drift.Value(
                jsonEncode(canonical.directorFields.toJson()),
              ),
              revision: drift.Value(revision),
              sourceKind: drift.Value(canonical.sourceKind.name),
              presetVoiceId: drift.Value(canonical.presetVoiceId),
              designPrompt: drift.Value(canonical.designPrompt),
              sampleAssetId: drift.Value(canonical.sampleAssetId),
              playbackRate: drift.Value(canonical.style.playbackRate),
              pace: drift.Value(canonical.style.pace.name),
              emotion: drift.Value(canonical.style.emotion),
              accent: drift.Value(canonical.style.accent),
              role: drift.Value(canonical.style.role),
              customInstruction: drift.Value(canonical.style.customInstruction),
              updatedAt: drift.Value(now),
            ),
          );

      return ConversationRole(
        id: existing.id,
        spaceId: space,
        name: canonical.name,
        tagline: canonical.tagline,
        templateId: canonical.templateId,
        directorPrompt: canonical.directorPrompt,
        directorFields: canonical.directorFields,
        revision: revision,
        sourceKind: canonical.sourceKind,
        presetVoiceId: canonical.presetVoiceId,
        designPrompt: canonical.designPrompt,
        sampleAssetId: canonical.sampleAssetId,
        style: canonical.style,
        createdAt: existing.createdAt.toUtc(),
        updatedAt: now,
      );
    });
  }

  Future<void> setDefaultRole(SpaceId space, String roleId) async {
    await _database.transaction(() async {
      final role = await _findRoleRow(space, roleId);
      if (role == null) {
        throw ArgumentError.value(
          roleId,
          'roleId',
          'conversation role does not belong to this space',
        );
      }
      await _writeDefault(space, role.id, _clock());
    });
    _bus.notify();
  }

  Future<ConversationRoleResolution?> resolveRole(
    SpaceId space,
    String roleId,
  ) async {
    final row = await _findRoleRow(space, roleId);
    if (row == null) {
      return null;
    }

    final role = _roleFromRow(row, space);
    final sourceKind = VoiceSourceKind.values.byName(row.sourceKind);
    String? sampleSha256;
    if (sourceKind == VoiceSourceKind.clone && row.sampleAssetId != null) {
      sampleSha256 = (await _findAssetRow(space, row.sampleAssetId!))?.sha256;
    }

    return ConversationRoleResolution(
      role: role,
      snapshot: ConversationRoleSnapshot(
        roleId: role.id,
        name: role.name,
        tagline: role.tagline,
        directorPrompt: role.directorPrompt,
        templateId: role.templateId,
        revision: role.revision,
      ),
      voice: VoiceSnapshot(
        profileName: role.name,
        sourceKind: sourceKind,
        presetVoiceId: role.presetVoiceId,
        designPrompt: role.designPrompt,
        sampleAssetId: role.sampleAssetId,
        sampleSha256: sampleSha256,
        style: role.style,
        instructionVersion: 1,
      ),
    );
  }

  /// Returns any existing role or creates the starter role for an empty space.
  ///
  /// This intentionally does not read or repair the legacy default-role setting;
  /// persisted default rows remain compatibility data only.
  Future<ConversationRole> ensureAtLeastOneRole(SpaceId space) {
    return _database.transaction(() async {
      final latest = await _findLatestRoleRow(space);
      if (latest != null) {
        return _roleFromRow(latest, space);
      }

      final role = await _insertRole(space, _buildStarterDraft(), _clock());
      return role;
    });
  }

  Future<ConversationRole> ensureDefaultRole(SpaceId space) {
    return _database.transaction(() async {
      final setting = await _findSettingRow(space);
      final storedDefaultId = setting?.defaultRoleId;
      if (storedDefaultId != null) {
        final storedDefault = await _findRoleRow(space, storedDefaultId);
        if (storedDefault != null) {
          return _roleFromRow(storedDefault, space);
        }
      }

      final latest = await _findLatestRoleRow(space);
      if (latest != null) {
        await _writeDefault(space, latest.id, _clock());
        return _roleFromRow(latest, space);
      }

      final now = _clock();
      final role = await _insertRole(space, _buildDefaultDraft(), now);
      await _writeDefault(space, role.id, now);
      return role;
    });
  }

  Future<RoleDeletion> deleteRole(SpaceId space, String roleId) async {
    final result = await _database.transaction(() async {
      final existing = await _findRoleRow(space, roleId);
      if (existing == null) {
        throw ArgumentError.value(
          roleId,
          'roleId',
          'conversation role does not belong to this space',
        );
      }

      final roles = await (_database.select(
        _database.conversationRoles,
      )..where((table) => table.spaceId.equals(space.value))).get();
      if (roles.length <= 1) {
        throw ArgumentError('至少保留一个对话角色');
      }

      final setting = await _findSettingRow(space);
      final wasDefault = setting?.defaultRoleId == roleId;

      await (_database.delete(_database.conversationRoles)..where(
            (table) =>
                table.id.equals(roleId) & table.spaceId.equals(space.value),
          ))
          .go();

      String? replacementDefaultRoleId;
      if (wasDefault) {
        final replacement = await _findLatestRoleRow(space);
        replacementDefaultRoleId = replacement!.id;
        await _writeDefault(space, replacement.id, _clock());
      }

      String? orphanedSampleAssetId;
      final sampleAssetId = existing.sampleAssetId;
      if (sampleAssetId != null) {
        final asset = await _findAssetRow(space, sampleAssetId);
        if (asset != null &&
            !await _hasRoleReference(space, sampleAssetId) &&
            !await _hasSessionReference(space, sampleAssetId)) {
          orphanedSampleAssetId = sampleAssetId;
        }
      }

      return RoleDeletion(
        roleId: roleId,
        replacementDefaultRoleId: replacementDefaultRoleId,
        orphanedSampleAssetId: orphanedSampleAssetId,
      );
    });
    _bus.notify();
    return result;
  }

  _CanonicalRoleDraft _buildDefaultDraft() {
    return _buildFallbackDraft(name: _defaultRoleName);
  }

  _CanonicalRoleDraft _buildStarterDraft() {
    return _buildFallbackDraft(name: _starterRoleName);
  }

  _CanonicalRoleDraft _buildFallbackDraft({required String name}) {
    final composed = _composer.compose(
      templateId: _defaultTemplateId,
      styleId: relaxedCasualStyleId,
      name: name,
      brief: '',
    );
    return _CanonicalRoleDraft(
      name: name,
      tagline: composed.tagline,
      templateId: _defaultTemplateId,
      directorPrompt: composed.directorPrompt,
      directorFields: composed.directorFields,
      sourceKind: VoiceSourceKind.presetCopy,
      presetVoiceId: defaultSystemVoiceId,
      designPrompt: null,
      sampleAssetId: null,
      style: const VoiceStyle(),
    );
  }

  Future<_CanonicalRoleDraft> _validateDraft(
    SpaceId space,
    ConversationRoleDraft draft,
  ) async {
    final name = draft.name.trim();
    final tagline = draft.tagline.trim();
    final templateId = draft.templateId.trim();
    final directorPrompt = draft.directorPrompt.trim();

    final validationError = _composer.validateRoleDraft(
      name: name,
      tagline: tagline,
      voiceDesignPrompt: draft.sourceKind == VoiceSourceKind.design
          ? draft.designPrompt?.trim() ?? ''
          : 'preset',
      directorPrompt: directorPrompt,
    );
    if (validationError != null) {
      throw ArgumentError(validationError);
    }
    if (templateId.isEmpty) {
      throw ArgumentError.value(
        draft.templateId,
        'templateId',
        'template id must not be empty',
      );
    }

    String? presetVoiceId;
    String? designPrompt;
    String? sampleAssetId;
    switch (draft.sourceKind) {
      case VoiceSourceKind.presetCopy:
        final normalizedPresetId = draft.presetVoiceId?.trim() ?? '';
        if (_findPreset(normalizedPresetId) == null) {
          throw ArgumentError.value(
            draft.presetVoiceId,
            'presetVoiceId',
            'unknown system voice preset',
          );
        }
        presetVoiceId = normalizedPresetId;
      case VoiceSourceKind.design:
        designPrompt = draft.designPrompt!.trim();
      case VoiceSourceKind.clone:
        final normalizedAssetId = draft.sampleAssetId?.trim() ?? '';
        if (normalizedAssetId.isEmpty ||
            await _findAssetRow(space, normalizedAssetId) == null) {
          throw ArgumentError.value(
            draft.sampleAssetId,
            'sampleAssetId',
            'clone sample does not belong to this space',
          );
        }
        sampleAssetId = normalizedAssetId;
    }

    return _CanonicalRoleDraft(
      name: name,
      tagline: tagline,
      templateId: templateId,
      directorPrompt: directorPrompt,
      directorFields: draft.directorFields,
      sourceKind: draft.sourceKind,
      presetVoiceId: presetVoiceId,
      designPrompt: designPrompt,
      sampleAssetId: sampleAssetId,
      style: draft.style,
    );
  }

  Future<ConversationRole> _insertRole(
    SpaceId space,
    _CanonicalRoleDraft draft,
    DateTime now,
  ) async {
    final id = _uuid.v4();
    await _database
        .into(_database.conversationRoles)
        .insert(
          app_db.ConversationRolesCompanion.insert(
            id: id,
            spaceId: space.value,
            name: draft.name,
            tagline: drift.Value(draft.tagline),
            templateId: draft.templateId,
            directorPrompt: draft.directorPrompt,
            directorFieldsJson: drift.Value(
              jsonEncode(draft.directorFields.toJson()),
            ),
            revision: const drift.Value(1),
            sourceKind: draft.sourceKind.name,
            presetVoiceId: drift.Value(draft.presetVoiceId),
            designPrompt: drift.Value(draft.designPrompt),
            sampleAssetId: drift.Value(draft.sampleAssetId),
            playbackRate: drift.Value(draft.style.playbackRate),
            pace: drift.Value(draft.style.pace.name),
            emotion: drift.Value(draft.style.emotion),
            accent: drift.Value(draft.style.accent),
            role: drift.Value(draft.style.role),
            customInstruction: drift.Value(draft.style.customInstruction),
            createdAt: now,
            updatedAt: now,
          ),
        );

    return ConversationRole(
      id: id,
      spaceId: space,
      name: draft.name,
      tagline: draft.tagline,
      templateId: draft.templateId,
      directorPrompt: draft.directorPrompt,
      directorFields: draft.directorFields,
      revision: 1,
      sourceKind: draft.sourceKind,
      presetVoiceId: draft.presetVoiceId,
      designPrompt: draft.designPrompt,
      sampleAssetId: draft.sampleAssetId,
      style: draft.style,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<app_db.ConversationRole?> _findRoleRow(SpaceId space, String roleId) {
    return (_database.select(_database.conversationRoles)..where(
          (table) =>
              table.id.equals(roleId) & table.spaceId.equals(space.value),
        ))
        .getSingleOrNull();
  }

  Future<app_db.ConversationRole?> _findLatestRoleRow(SpaceId space) {
    return (_database.select(_database.conversationRoles)
          ..where((table) => table.spaceId.equals(space.value))
          ..orderBy([
            (table) => drift.OrderingTerm(
              expression: table.updatedAt,
              mode: drift.OrderingMode.desc,
            ),
            (table) => drift.OrderingTerm(expression: table.id),
          ])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<app_db.ConversationRoleSetting?> _findSettingRow(SpaceId space) {
    return (_database.select(
      _database.conversationRoleSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
  }

  Future<void> _writeDefault(SpaceId space, String roleId, DateTime now) {
    return _database
        .into(_database.conversationRoleSettings)
        .insertOnConflictUpdate(
          app_db.ConversationRoleSettingsCompanion.insert(
            spaceId: space.value,
            defaultRoleId: drift.Value(roleId),
            updatedAt: now,
          ),
        );
  }

  Future<app_db.VoiceAsset?> _findAssetRow(SpaceId space, String assetId) {
    return (_database.select(_database.voiceAssets)..where(
          (table) =>
              table.id.equals(assetId) & table.spaceId.equals(space.value),
        ))
        .getSingleOrNull();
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

  ConversationRole _roleFromRow(app_db.ConversationRole row, SpaceId space) {
    return ConversationRole(
      id: row.id,
      spaceId: space,
      name: row.name,
      tagline: row.tagline,
      templateId: row.templateId,
      directorPrompt: row.directorPrompt,
      directorFields: _decodeDirectorFields(row.directorFieldsJson),
      revision: row.revision,
      sourceKind: VoiceSourceKind.values.byName(row.sourceKind),
      presetVoiceId: row.presetVoiceId,
      designPrompt: row.designPrompt,
      sampleAssetId: row.sampleAssetId,
      style: _styleFromRow(row),
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }

  DirectorFields _decodeDirectorFields(String value) {
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map<String, dynamic>) {
        return DirectorFields.fromJson(decoded);
      }
    } on FormatException {
      // A malformed legacy row should remain readable with empty guided fields.
    }
    return DirectorFields.fromJson(const {});
  }

  VoiceStyle _styleFromRow(app_db.ConversationRole row) {
    return VoiceStyle(
      playbackRate: row.playbackRate,
      pace: VoicePace.fromJson(row.pace),
      role: row.role,
      emotion: row.emotion,
      accent: row.accent,
      customInstruction: row.customInstruction,
    );
  }

  SystemVoicePreset? _findPreset(String presetVoiceId) {
    for (final preset in systemVoicePresets) {
      if (preset.providerVoiceId == presetVoiceId) {
        return preset;
      }
    }
    return null;
  }
}

class _CanonicalRoleDraft {
  const _CanonicalRoleDraft({
    required this.name,
    required this.tagline,
    required this.templateId,
    required this.directorPrompt,
    required this.directorFields,
    required this.sourceKind,
    required this.presetVoiceId,
    required this.designPrompt,
    required this.sampleAssetId,
    required this.style,
  });

  final String name;
  final String tagline;
  final String templateId;
  final String directorPrompt;
  final DirectorFields directorFields;
  final VoiceSourceKind sourceKind;
  final String? presetVoiceId;
  final String? designPrompt;
  final String? sampleAssetId;
  final VoiceStyle style;
}
