import '../../../core/db/app_database.dart' as app_db;
import '../data/conversation_role_migration_service.dart';
import '../data/conversation_role_voice_migration_service.dart';
import '../data/local_ai_file_store.dart';
import '../data/local_session_repository.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';

class LocalAiBootstrap {
  LocalAiBootstrap({
    required this._database,
    required this._sessions,
    required this._files,
    required this._migration,
    required this._voiceMigration,
    this._onError,
  });

  final app_db.AppDatabase _database;
  final LocalSessionRepository _sessions;
  final LocalAiFileStore _files;
  final ConversationRoleMigrationService _migration;
  final ConversationRoleVoiceMigrationService _voiceMigration;
  final void Function(Object error, StackTrace stackTrace, String source)?
  _onError;

  Future<LocalRecoveryReport> run() async {
    try {
      await _migration.run(SpaceId.guest());
    } catch (error, stackTrace) {
      // A damaged legacy source must not prevent recovery of usable sessions.
      // The migration transaction is rolled back and retried on next startup.
      _onError?.call(error, stackTrace, 'conversation-role-migration');
    }

    var voiceMigrationComplete = false;
    try {
      await _voiceMigration.run(SpaceId.guest());
      voiceMigrationComplete = true;
    } catch (error, stackTrace) {
      _onError?.call(
        error,
        stackTrace,
        ConversationRoleVoiceMigrationService.diagnosticSource,
      );
    }

    final recovery = await _sessions.recoverInterruptedState();

    var removedOrphanFiles = 0;
    if (voiceMigrationComplete) {
      final voiceProfiles = await _database
          .select(_database.voiceProfiles)
          .get();
      final sessions = await _database.select(_database.chatSessions).get();
      final roles = await _database.select(_database.conversationRoles).get();
      final referencedAssetIds = <String>{
        // Legacy profiles are retained read-only for compatibility. A migrated
        // role may share its sample with the original profile, so startup
        // cleanup must not delete the asset out from under that profile.
        for (final profile in voiceProfiles)
          if (profile.sampleAssetId != null) profile.sampleAssetId!,
        for (final session in sessions)
          if (session.snapshotVoiceAssetId != null)
            session.snapshotVoiceAssetId!,
        for (final role in roles)
          if (role.sampleAssetId != null) role.sampleAssetId!,
      };
      final assets = await _database.select(_database.voiceAssets).get();
      final orphanAssetIds = assets
          .where((asset) => !referencedAssetIds.contains(asset.id))
          .map((asset) => asset.id)
          .toList(growable: false);

      if (orphanAssetIds.isNotEmpty) {
        await _database.transaction(() async {
          await (_database.delete(
            _database.voiceAssets,
          )..where((table) => table.id.isIn(orphanAssetIds))).go();
        });
      }

      final referencedPaths = await _sessions.listReferencedRelativePaths();
      removedOrphanFiles = await _files.cleanupOrphans(referencedPaths);
    }

    return LocalRecoveryReport(
      interruptedMessages: recovery.interruptedMessages,
      missingAudioSegments: recovery.missingAudioSegments,
      removedOrphanFiles: removedOrphanFiles,
    );
  }
}
