import '../../../core/db/database_snapshot_service.dart';
import '../data/conversation_role_repository.dart';
import '../data/local_voice_repository.dart';
import '../domain/space_id.dart';

/// Restores the guest-space defaults that a transferred snapshot may not carry.
class LocalAiSnapshotRepairer {
  const LocalAiSnapshotRepairer({
    required LocalVoiceRepository voices,
    required ConversationRoleRepository roles,
  }) : this._(voices, roles);

  const LocalAiSnapshotRepairer._(this._voices, this._roles);

  final LocalVoiceRepository _voices;
  final ConversationRoleRepository _roles;

  Future<void> repairAfterImport(Set<SnapshotSection> sections) async {
    final space = SpaceId.guest();
    if (sections.contains(SnapshotSection.conversationRoles)) {
      if ((await _roles.listRoles(space)).isEmpty) {
        await _roles.ensureAtLeastOneRole(space);
      }
      await _roles.ensureDefaultRole(space);
    }
    if (sections.contains(SnapshotSection.voicePreferences)) {
      await _voices.ensureDefaultSelection(space);
    }
  }
}
