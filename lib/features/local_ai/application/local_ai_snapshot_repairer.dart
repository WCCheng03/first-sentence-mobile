import '../../../core/db/database_snapshot_service.dart';
import '../data/conversation_role_repository.dart';
import '../data/fish_tts_settings_repository.dart';
import '../data/fish_voice_repository.dart';
import '../data/local_voice_repository.dart';
import '../domain/space_id.dart';

/// Restores the guest-space defaults that a transferred snapshot may not carry.
class LocalAiSnapshotRepairer {
  const LocalAiSnapshotRepairer({
    required LocalVoiceRepository voices,
    required ConversationRoleRepository roles,
    required FishVoiceRepository fishVoices,
    required FishTtsSettingsRepository fishSettings,
  }) : this._(voices, roles, fishVoices, fishSettings);

  const LocalAiSnapshotRepairer._(
    this._voices,
    this._roles,
    this._fishVoices,
    this._fishSettings,
  );

  final LocalVoiceRepository _voices;
  final ConversationRoleRepository _roles;
  final FishVoiceRepository _fishVoices;
  final FishTtsSettingsRepository _fishSettings;

  Future<void> repairAfterImport(
    Set<SnapshotSection> sections, {
    required bool sourceLackedFishVoicesTable,
  }) async {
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
    if (sections.contains(SnapshotSection.aiServices) &&
        sourceLackedFishVoicesTable &&
        (await _fishVoices.listVoices(space)).isEmpty) {
      final legacyReferenceId = await _fishSettings.readLegacyReferenceId(
        space,
      );
      if (legacyReferenceId != null && legacyReferenceId.trim().isNotEmpty) {
        await _fishVoices.seedLegacyVoiceIfEmpty(
          space: space,
          referenceId: legacyReferenceId,
        );
      }
    }
  }
}
