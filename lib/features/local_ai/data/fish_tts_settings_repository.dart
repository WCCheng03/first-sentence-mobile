import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart' as app_db;
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';

class FishTtsSettingsRepository {
  FishTtsSettingsRepository(this._database, {DateTime Function()? clock})
    : _clock = clock ?? (() => DateTime.now().toUtc());

  final app_db.AppDatabase _database;
  final DateTime Function() _clock;

  /// Reads the global Fish model for preview and new-conversation defaults.
  Future<FishTtsModel> readModel(SpaceId space) async {
    final row = await _selectRow(space);
    return FishTtsModel.tryParse(row?.fishModel) ?? FishTtsModel.s3Pro;
  }

  /// Returns global Fish settings when the space has a settings row.
  ///
  /// The legacy reference column is intentionally ignored here; an empty or
  /// missing reference no longer distinguishes a configured row.
  Future<FishTtsSettings?> read(SpaceId space) async {
    final row = await _selectRow(space);
    if (row == null) {
      return null;
    }
    return FishTtsSettings(
      model: FishTtsModel.tryParse(row.fishModel) ?? FishTtsModel.s3Pro,
    );
  }

  /// Reads the raw legacy reference for snapshot repair only.
  ///
  /// Runtime Fish voice selection comes from `fish_voices`. This value is
  /// deliberately not trimmed so later repair can preserve the persisted data.
  Future<String?> readLegacyReferenceId(SpaceId space) async {
    return (await _selectRow(space))?.fishReferenceId;
  }

  Future<void> save(SpaceId space, FishTtsSettings settings) async {
    await _database
        .into(_database.ttsSettings)
        .insertOnConflictUpdate(
          app_db.TtsSettingsCompanion.insert(
            spaceId: space.value,
            fishModel: Value(settings.model.wireId),
            updatedAt: _clock(),
          ),
        );
  }

  Future<int> fishSessionCount(SpaceId space) async {
    final count = _database.chatSessions.id.count();
    final query = _database.selectOnly(_database.chatSessions)
      ..addColumns([count])
      ..where(
        _database.chatSessions.spaceId.equals(space.value) &
            _database.chatSessions.ttsProvider.equals(
              TtsProviderKind.fish.name,
            ),
      );
    return (await query.getSingle()).read(count) ?? 0;
  }

  Future<app_db.TtsSetting?> _selectRow(SpaceId space) {
    return (_database.select(
      _database.ttsSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
  }
}
