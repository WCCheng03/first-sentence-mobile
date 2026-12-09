import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart' as app_db;
import '../domain/fish_voice.dart';
import '../domain/space_id.dart';

/// Persists named Fish Audio reference voices per space.
///
/// The `reference_id` is immutable after creation: there is intentionally no
/// method that can rewrite it, matching the product rule that an existing
/// session keeps its original voice even after renaming or deletion.
class FishVoiceRepository {
  FishVoiceRepository(this._database, {Uuid? uuid, DateTime Function()? clock})
    : _uuid = uuid ?? Uuid(),
      _clock = clock ?? (() => DateTime.now().toUtc());

  static const String _legacyVoiceName = '默认 Fish 声音';

  final app_db.AppDatabase _database;
  final Uuid _uuid;
  final DateTime Function() _clock;

  Future<List<FishVoice>> listVoices(SpaceId space) async {
    final rows =
        await (_database.select(_database.fishVoices)
              ..where((table) => table.spaceId.equals(space.value))
              ..orderBy([
                (table) => drift.OrderingTerm(
                  expression: table.updatedAt,
                  mode: drift.OrderingMode.desc,
                ),
                // Rows written in the same clock tick keep their insertion
                // order, so listVoices always reports newest first.
                (table) => drift.OrderingTerm(
                  expression: _database.fishVoices.rowId,
                  mode: drift.OrderingMode.desc,
                ),
                (table) => drift.OrderingTerm(expression: table.id),
              ]))
            .get();
    return rows.map((row) => _voiceFromRow(row, space)).toList(growable: false);
  }

  Future<FishVoice?> getVoice(SpaceId space, String voiceId) async {
    final row = await _findVoiceRow(space, voiceId);
    return row == null ? null : _voiceFromRow(row, space);
  }

  Future<FishVoice> createVoice({
    required SpaceId space,
    required String name,
    required String referenceId,
  }) async {
    final normalized = _ValidatedVoiceInput(
      _validatedName(name),
      _validatedReferenceId(referenceId),
    );
    final now = _clock();
    final id = _uuid.v4();

    return _database.transaction(() async {
      await _ensureNoDuplicateName(space, normalized.name, excludeId: null);
      await _ensureNoDuplicateReferenceId(
        space,
        normalized.referenceId,
        excludeId: null,
      );
      await _database
          .into(_database.fishVoices)
          .insert(
            app_db.FishVoicesCompanion.insert(
              id: id,
              spaceId: space.value,
              name: normalized.name,
              referenceId: normalized.referenceId,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return FishVoice(
        id: id,
        spaceId: space,
        name: normalized.name,
        referenceId: normalized.referenceId,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  Future<FishVoice> renameVoice({
    required SpaceId space,
    required String voiceId,
    required String name,
  }) async {
    final trimmedName = _validatedName(name);
    final now = _clock();

    return _database.transaction(() async {
      final row = await _findVoiceRow(space, voiceId);
      if (row == null) {
        throw const FishVoiceException(
          FishVoiceErrorCode.notFound,
          'Fish 声音不存在或已被删除。',
        );
      }
      await _ensureNoDuplicateName(space, trimmedName, excludeId: voiceId);
      await (_database.update(_database.fishVoices)..where(
            (table) =>
                table.id.equals(voiceId) & table.spaceId.equals(space.value),
          ))
          .write(
            app_db.FishVoicesCompanion(
              name: drift.Value(trimmedName),
              updatedAt: drift.Value(now),
            ),
          );
      return _voiceFromRow(
        row,
        space,
      ).copyWith(name: trimmedName, updatedAt: now);
    });
  }

  Future<void> deleteVoice({
    required SpaceId space,
    required String voiceId,
  }) async {
    await _database.transaction(() async {
      final voice = await _findVoiceRow(space, voiceId);
      if (voice == null) {
        return;
      }
      final configs =
          await (_database.select(_database.voiceProviderProfiles)..where(
                (row) =>
                    row.spaceId.equals(space.value) &
                    row.modality.equals('tts') &
                    row.adapterType.equals('fish_tts'),
              ))
              .get();
      for (final config in configs) {
        final decoded = jsonDecode(config.extraParamsJson);
        if (decoded is! Map || decoded['defaultVoiceId'] != voice.referenceId) {
          continue;
        }
        final updated = <String, Object?>{
          for (final entry in decoded.entries) '${entry.key}': entry.value,
        }..remove('defaultVoiceId');
        await (_database.update(_database.voiceProviderProfiles)..where(
              (row) =>
                  row.id.equals(config.id) & row.spaceId.equals(space.value),
            ))
            .write(
              app_db.VoiceProviderProfilesCompanion(
                extraParamsJson: drift.Value(jsonEncode(updated)),
                updatedAt: drift.Value(_clock()),
              ),
            );
      }
      await (_database.delete(_database.fishVoices)..where(
            (table) =>
                table.id.equals(voiceId) & table.spaceId.equals(space.value),
          ))
          .go();
    });
  }

  /// Creates the one default Fish voice for a space whose only legacy
  /// configuration is `tts_settings.fish_reference_id`.
  ///
  /// Returns null when the space already owns at least one Fish voice so a
  /// repeated call never produces a second default row.
  Future<FishVoice?> seedLegacyVoiceIfEmpty({
    required SpaceId space,
    required String referenceId,
  }) async {
    final normalizedReferenceId = _validatedReferenceId(referenceId);
    final now = _clock();
    final id = _uuid.v4();

    return _database.transaction(() async {
      final existing = await (_database.select(
        _database.fishVoices,
      )..where((table) => table.spaceId.equals(space.value))).get();
      if (existing.isNotEmpty) {
        return null;
      }
      await _database
          .into(_database.fishVoices)
          .insert(
            app_db.FishVoicesCompanion.insert(
              id: id,
              spaceId: space.value,
              name: _legacyVoiceName,
              referenceId: normalizedReferenceId,
              createdAt: now,
              updatedAt: now,
            ),
          );
      return FishVoice(
        id: id,
        spaceId: space,
        name: _legacyVoiceName,
        referenceId: normalizedReferenceId,
        createdAt: now,
        updatedAt: now,
      );
    });
  }

  Future<app_db.FishVoiceRow?> _findVoiceRow(SpaceId space, String voiceId) {
    return (_database.select(_database.fishVoices)..where(
          (table) =>
              table.id.equals(voiceId) & table.spaceId.equals(space.value),
        ))
        .getSingleOrNull();
  }

  Future<void> _ensureNoDuplicateName(
    SpaceId space,
    String name, {
    required String? excludeId,
  }) async {
    final normalized = name.toLowerCase();
    final query = _database.select(_database.fishVoices)
      ..where(
        (table) =>
            table.spaceId.equals(space.value) &
            table.name.lower().equals(normalized),
      );
    if (excludeId != null) {
      query.where((table) => table.id.isNotIn([excludeId]));
    }
    final row = await query.getSingleOrNull();
    if (row != null) {
      throw FishVoiceException(
        FishVoiceErrorCode.duplicateName,
        '名称“${row.name}”已被使用，请换一个名字。',
      );
    }
  }

  Future<void> _ensureNoDuplicateReferenceId(
    SpaceId space,
    String referenceId, {
    required String? excludeId,
  }) async {
    final query = _database.select(_database.fishVoices)
      ..where(
        (table) =>
            table.spaceId.equals(space.value) &
            table.referenceId.equals(referenceId),
      );
    if (excludeId != null) {
      query.where((table) => table.id.isNotIn([excludeId]));
    }
    final row = await query.getSingleOrNull();
    if (row != null) {
      throw FishVoiceException(
        FishVoiceErrorCode.duplicateReferenceId,
        '这个 reference_id 已经保存为“${row.name}”，无需重复添加。',
      );
    }
  }

  FishVoice _voiceFromRow(app_db.FishVoiceRow row, SpaceId space) {
    return FishVoice(
      id: row.id,
      spaceId: space,
      name: row.name,
      referenceId: row.referenceId,
      createdAt: row.createdAt.toUtc(),
      updatedAt: row.updatedAt.toUtc(),
    );
  }
}

class _ValidatedVoiceInput {
  const _ValidatedVoiceInput(this.name, this.referenceId);

  final String name;
  final String referenceId;
}

final RegExp _controlCharacters = RegExp(r'[\u0000-\u001F\u007F-\u009F]');

String _validatedName(String value) {
  final normalized = value.trim();
  if (normalized.isEmpty) {
    throw const FishVoiceException(FishVoiceErrorCode.invalidName, '声音名称不能为空。');
  }
  if (normalized.length > 40) {
    throw const FishVoiceException(
      FishVoiceErrorCode.invalidName,
      '声音名称不能超过 40 个字符。',
    );
  }
  if (_controlCharacters.hasMatch(normalized)) {
    throw const FishVoiceException(
      FishVoiceErrorCode.invalidName,
      '声音名称不能包含控制字符。',
    );
  }
  return normalized;
}

String _validatedReferenceId(String value) {
  final normalized = value.trim();
  if (normalized.isEmpty) {
    throw const FishVoiceException(
      FishVoiceErrorCode.invalidReferenceId,
      'Fish reference_id 不能为空。',
    );
  }
  if (_controlCharacters.hasMatch(normalized)) {
    throw const FishVoiceException(
      FishVoiceErrorCode.invalidReferenceId,
      'Fish reference_id 不能包含控制字符。',
    );
  }
  return normalized;
}
