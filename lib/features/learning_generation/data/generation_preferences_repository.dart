import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';

/// Persists generation choices in the existing local sync-state table.
class GenerationPreferencesRepository {
  const GenerationPreferencesRepository(this._database);

  static const String networkAutoRetryEnabledKey =
      'learning_generation.network_auto_retry_enabled';

  final AppDatabase _database;

  /// Auto retry is enabled unless the user explicitly saved `false`.
  Future<bool> readNetworkAutoRetryEnabled() async {
    final row =
        await (_database.select(_database.syncState)
              ..where((table) => table.key.equals(networkAutoRetryEnabledKey)))
            .getSingleOrNull();
    if (row == null) {
      return true;
    }
    return row.value?.trim().toLowerCase() != 'false';
  }

  Future<void> writeNetworkAutoRetryEnabled(bool enabled) async {
    await _database
        .into(_database.syncState)
        .insertOnConflictUpdate(
          SyncStateCompanion.insert(
            key: networkAutoRetryEnabledKey,
            value: Value(enabled ? 'true' : 'false'),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
  }

  Future<void> clear() async {
    await (_database.delete(
      _database.syncState,
    )..where((table) => table.key.equals(networkAutoRetryEnabledKey))).go();
  }
}
