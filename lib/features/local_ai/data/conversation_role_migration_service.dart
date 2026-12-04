import 'package:drift/drift.dart' as drift;

import '../../../core/db/app_database.dart' as app_db;
import '../domain/conversation_role.dart';
import '../domain/conversation_role_prompt_composer.dart';
import '../domain/conversation_style.dart';
import '../domain/space_id.dart';
import 'conversation_role_repository.dart';

/// One-time repair of legacy conversation-role text.
///
/// The v10-to-v11 schema migration already copied legacy profiles with their
/// IDs. This service fills in missing role text and repairs/creates the default
/// role without reading or writing the legacy voice columns.
class ConversationRoleMigrationService {
  ConversationRoleMigrationService({
    required this._database,
    required this._roles,
    this._composer = const RolePromptComposer(),
    DateTime Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().toUtc());

  static const String migrationKey = 'conversation_roles.legacy_migrated.v1';

  static const String _legacyTemplateId = 'legacy_voice';
  static const String _defaultTemplateId = 'patient_tutor';
  static const String _defaultRoleName = '默认语伴';

  final app_db.AppDatabase _database;
  final ConversationRoleRepository _roles;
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
      final needsIdentity = role.directorFields.identity.trim().isEmpty;
      if (!needsTagline && !needsPrompt && !needsIdentity) {
        continue;
      }

      final composed = _composeLegacyRole(role);
      final directorFields = needsPrompt
          ? composed.directorFields
          : needsIdentity
          ? DirectorFields.fromJson({
              ...role.directorFields.toJson(),
              'identity': composed.directorFields.identity,
            })
          : role.directorFields;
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
          directorFields: directorFields,
        ),
      );
    }
  }

  Future<ConversationRole> _resolveDefaultRole(SpaceId space) async {
    final existingDefault = await _roles.getDefaultRole(space);
    if (existingDefault != null) {
      return existingDefault;
    }

    final roles = await _roles.listRoles(space);
    if (roles.isNotEmpty) {
      return roles.first;
    }
    return _roles.createRole(space, _defaultDraft());
  }

  _ComposedLegacyRole _composeLegacyRole(ConversationRole role) {
    final base = _composer.compose(
      templateId: _defaultTemplateId,
      styleId: relaxedCasualStyleId,
      name: role.name,
      brief: '',
    );
    final fields = DirectorFields(
      identity: base.directorFields.identity,
      speechHabits: base.directorFields.speechHabits,
      performance: base.directorFields.performance,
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

  ConversationRoleDraft _defaultDraft() {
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
