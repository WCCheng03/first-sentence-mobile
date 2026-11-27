import 'package:drift/drift.dart' as drift;

import '../../../core/db/app_database.dart' as app_db;
import '../domain/conversation_role.dart';
import '../domain/conversation_role_prompt_composer.dart';
import '../domain/conversation_style.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import 'conversation_role_repository.dart';
import 'local_voice_repository.dart';

/// One-time migration from the legacy voice tables into conversation roles.
///
/// The v10-to-v11 schema migration already copied legacy profiles with their
/// IDs. This service fills in the role prompts and repairs/creates the default
/// role from the legacy voice selection. This migration does not delete legacy
/// voice tables or rows.
class ConversationRoleMigrationService {
  ConversationRoleMigrationService({
    required this._database,
    required this._roles,
    required this._voices,
    this._composer = const RolePromptComposer(),
    DateTime Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().toUtc());

  static const String migrationKey = 'conversation_roles.legacy_migrated.v1';

  static const String _legacyTemplateId = 'legacy_voice';
  static const String _defaultTemplateId = 'patient_tutor';
  static const String _defaultRoleName = '默认语伴';

  final app_db.AppDatabase _database;
  final ConversationRoleRepository _roles;
  final LocalVoiceRepository _voices;
  final RolePromptComposer _composer;
  final DateTime Function() _clock;

  Future<void> run(SpaceId space) async {
    if (await _isComplete()) {
      return;
    }

    await _database.transaction(() async {
      // Recheck inside the transaction so two startup paths cannot both write
      // the one-time migration.
      if (await _isComplete()) {
        return;
      }

      await _backfillLegacyRoles(space);
      final defaultRole = await _resolveDefaultRole(space);
      await _roles.setDefaultRole(space, defaultRole.id);

      // This is the last write in the transaction. A failed migration rolls
      // the marker back with all role changes and retries on the next start.
      await _database
          .into(_database.syncState)
          .insert(
            app_db.SyncStateCompanion.insert(
              key: migrationKey,
              value: drift.Value('true'),
              updatedAt: drift.Value(_clock()),
            ),
            mode: drift.InsertMode.insertOrIgnore,
          );
    });
  }

  Future<bool> _isComplete() async {
    final row = await (_database.select(
      _database.syncState,
    )..where((table) => table.key.equals(migrationKey))).getSingleOrNull();
    return row != null;
  }

  Future<void> _backfillLegacyRoles(SpaceId space) async {
    final roles = await _roles.listRoles(space);
    for (final role in roles) {
      if (role.templateId != _legacyTemplateId) {
        continue;
      }

      final needsTagline = role.tagline.trim().isEmpty;
      final needsPrompt = role.directorPrompt.trim().isEmpty;
      if (!needsTagline && !needsPrompt) {
        continue;
      }

      final composed = _composeLegacyRole(role);
      await _roles.updateRole(
        space,
        role.id,
        ConversationRoleDraft(
          name: role.name,
          tagline: needsTagline ? composed.tagline : role.tagline,
          templateId: role.templateId,
          directorPrompt: needsPrompt
              ? composed.directorPrompt
              : role.directorPrompt,
          directorFields: needsPrompt
              ? composed.directorFields
              : role.directorFields,
          sourceKind: role.sourceKind,
          presetVoiceId: role.presetVoiceId,
          designPrompt: role.designPrompt,
          sampleAssetId: role.sampleAssetId,
          style: role.style,
        ),
      );
    }
  }

  Future<ConversationRole> _resolveDefaultRole(SpaceId space) async {
    final selection = await _voices.getSelection(space);
    if (selection.kind == VoiceSelectionKind.custom) {
      final profileId = selection.profileId;
      if (profileId != null) {
        final migrated = await _roles.getRole(space, profileId);
        if (migrated != null) {
          return migrated;
        }
      }
    }

    final snapshot = await _voices.resolveEnabledSnapshot(space);
    final existing = await _findMatchingDefaultRole(space, snapshot);
    if (existing != null) {
      return existing;
    }
    return _roles.createRole(space, _defaultDraftFromSnapshot(snapshot));
  }

  Future<ConversationRole?> _findMatchingDefaultRole(
    SpaceId space,
    VoiceSnapshot snapshot,
  ) async {
    final roles = await _roles.listRoles(space);
    for (final role in roles) {
      if (role.name != _defaultRoleName ||
          role.templateId != _defaultTemplateId ||
          role.sourceKind != snapshot.sourceKind ||
          role.presetVoiceId != snapshot.presetVoiceId ||
          role.designPrompt != snapshot.designPrompt ||
          role.sampleAssetId != snapshot.sampleAssetId) {
        continue;
      }
      return role;
    }
    return null;
  }

  _ComposedLegacyRole _composeLegacyRole(ConversationRole role) {
    final base = _composer.compose(
      templateId: _defaultTemplateId,
      styleId: relaxedCasualStyleId,
      name: role.name,
      brief: '',
    );
    final style = role.style;
    final legacyParts = <String>[
      if (style.emotion.trim().isNotEmpty) '情绪：${style.emotion.trim()}',
      if (style.role.trim().isNotEmpty) '角色：${style.role.trim()}',
      if (style.accent.trim().isNotEmpty) '口音：${style.accent.trim()}',
      if (style.pace != VoicePace.natural) '语速：${style.pace.label}',
      if (style.customInstruction.trim().isNotEmpty)
        '补充要求：${style.customInstruction.trim()}',
    ];
    final performance = legacyParts.isEmpty
        ? base.directorFields.performance
        : '${base.directorFields.performance}\n旧版声音设定：${legacyParts.join('；')}。';
    final fields = DirectorFields(
      identity: base.directorFields.identity,
      speechHabits: base.directorFields.speechHabits,
      performance: performance,
      languagePractice: base.directorFields.languagePractice,
      conversationStyle: base.directorFields.conversationStyle,
      userBrief: base.directorFields.userBrief,
    );

    return _ComposedLegacyRole(
      tagline: base.tagline,
      directorPrompt: _composer.buildDirectorPrompt(
        name: role.name,
        fields: fields,
      ),
      directorFields: fields,
    );
  }

  ConversationRoleDraft _defaultDraftFromSnapshot(VoiceSnapshot snapshot) {
    final composed = _composer.compose(
      templateId: _defaultTemplateId,
      styleId: relaxedCasualStyleId,
      name: _defaultRoleName,
      brief: '',
    );
    return ConversationRoleDraft(
      name: _defaultRoleName,
      tagline: composed.tagline,
      templateId: _defaultTemplateId,
      directorPrompt: composed.directorPrompt,
      directorFields: composed.directorFields,
      sourceKind: snapshot.sourceKind,
      presetVoiceId: snapshot.presetVoiceId,
      designPrompt: snapshot.designPrompt,
      sampleAssetId: snapshot.sampleAssetId,
      style: snapshot.style,
    );
  }
}

class _ComposedLegacyRole {
  const _ComposedLegacyRole({
    required this.tagline,
    required this.directorPrompt,
    required this.directorFields,
  });

  final String tagline;
  final String directorPrompt;
  final DirectorFields directorFields;
}
