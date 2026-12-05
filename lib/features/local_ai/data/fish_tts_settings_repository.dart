import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart' as app_db;
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';

class FishTtsSettingsRepository {
  FishTtsSettingsRepository(this._database, {DateTime Function()? clock})
    : _clock = clock ?? (() => DateTime.now().toUtc());

  final app_db.AppDatabase _database;
  final DateTime Function() _clock;

  /// Reads only the per-space Fish model, independent of the legacy
  /// reference ID stored in the same row.
  Future<FishTtsModel> readModel(SpaceId space) async {
    final row = await (_database.select(
      _database.ttsSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
    return FishTtsModel.tryParse(row?.fishModel) ?? FishTtsModel.s3Pro;
  }

  Future<FishTtsSettings?> read(SpaceId space) async {
    final row = await (_database.select(
      _database.ttsSettings,
    )..where((table) => table.spaceId.equals(space.value))).getSingleOrNull();
    if (row == null) {
      return null;
    }

    final referenceId = row.fishReferenceId?.trim();
    if (referenceId == null || referenceId.isEmpty) {
      return null;
    }
    return FishTtsSettings(
      referenceId: referenceId,
      model: FishTtsModel.tryParse(row.fishModel) ?? FishTtsModel.s3Pro,
    );
  }

  Future<void> save(SpaceId space, FishTtsSettings settings) async {
    final referenceId = _validatedReferenceId(settings.referenceId);
    await _database.transaction(() async {
      await _database
          .into(_database.ttsSettings)
          .insertOnConflictUpdate(
            app_db.TtsSettingsCompanion.insert(
              spaceId: space.value,
              fishReferenceId: Value(referenceId),
              fishModel: Value(settings.model.wireId),
              updatedAt: _clock(),
            ),
          );
    });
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
}

final RegExp _controlCharacters = RegExp(r'[\u0000-\u001F\u007F-\u009F]');

String _validatedReferenceId(String value) {
  final normalized = value.trim();
  if (normalized.isEmpty) {
    throw ArgumentError.value(value, 'referenceId', 'must not be empty');
  }
  if (_controlCharacters.hasMatch(normalized)) {
    throw ArgumentError.value(
      value,
      'referenceId',
      'must not contain control characters',
    );
  }
  return normalized;
}
