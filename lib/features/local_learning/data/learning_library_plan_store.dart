import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../core/db/app_database.dart';
import '../domain/canonical_words.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_models.dart';
import 'learning_mappers.dart';

/// The single learning plan and its material selection. Opens no transactions
/// of its own: the facade owns the boundary for [savePlan].
class LearningLibraryPlanStore {
  LearningLibraryPlanStore(this._database, {LearningClock? clock, Uuid? uuid})
    : _clock = clock ?? const SystemLearningClock(),
      _uuid = uuid ?? const Uuid();

  final AppDatabase _database;
  final LearningClock _clock;
  final Uuid _uuid;

  Future<LearningPlan?> currentPlan() async {
    final row = await (_database.select(
      _database.learningPlans,
    )..limit(1)).getSingleOrNull();
    if (row == null) return null;
    return planFromRow(row, materialIds: await materialIdsForPlan(row.id));
  }

  /// Whether every selected material exists and belongs to the plan language.
  ///
  /// An empty selection is not usable: the plan must keep its history but
  /// send the learner back to reselect materials.
  Future<bool> hasValidPlanMaterials(LearningPlan plan) async {
    final materialIds = plan.materialIds.toSet();
    if (materialIds.isEmpty) return false;
    final rows = await (_database.select(
      _database.learningPacks,
    )..where((row) => row.id.isIn(materialIds.toList()))).get();
    if (rows.length != materialIds.length) return false;
    final languageCode = normalizeLanguageCode(plan.languageCode);
    return rows.every(
      (row) => normalizeLanguageCode(row.languageCode) == languageCode,
    );
  }

  /// Creates the one plan or updates its material selection in place.
  ///
  /// Material IDs are stored and returned sorted by pack ID so round-trips
  /// stay deterministic. Must run inside a caller-provided transaction.
  Future<LearningPlan> savePlan({
    required String languageCode,
    required List<String> materialIds,
    required int dailyNewCount,
  }) async {
    final normalizedLanguage = normalizeLanguageCode(
      _requiredText(languageCode, 'languageCode'),
    );
    final normalizedMaterials = <String>[];
    for (final id in materialIds) {
      final normalized = normalizeDisplayText(id);
      if (normalized.isEmpty) {
        throw ArgumentError.value(
          materialIds,
          'materialIds',
          'Must not contain empty IDs.',
        );
      }
      if (!normalizedMaterials.contains(normalized)) {
        normalizedMaterials.add(normalized);
      }
    }
    normalizedMaterials.sort();
    if (normalizedMaterials.isEmpty) {
      throw ArgumentError.value(
        materialIds,
        'materialIds',
        'Must not be empty.',
      );
    }
    if (dailyNewCount < 1 || dailyNewCount > 100) {
      throw ArgumentError.value(
        dailyNewCount,
        'dailyNewCount',
        'Must be between 1 and 100.',
      );
    }
    final now = _clock.nowUtc();

    final materialRows = await (_database.select(
      _database.learningPacks,
    )..where((row) => row.id.isIn(normalizedMaterials))).get();
    final knownIds = materialRows.map((row) => row.id).toSet();
    final unknown = normalizedMaterials
        .where((id) => !knownIds.contains(id))
        .toList(growable: false);
    if (unknown.isNotEmpty) {
      throw ArgumentError.value(
        materialIds,
        'materialIds',
        'Unknown material: ${unknown.first}.',
      );
    }
    final foreign = materialRows
        .where(
          (row) =>
              normalizeLanguageCode(row.languageCode) != normalizedLanguage,
        )
        .map((row) => row.id)
        .toList(growable: false);
    if (foreign.isNotEmpty) {
      throw ArgumentError.value(
        materialIds,
        'materialIds',
        'Material ${foreign.first} belongs to another language.',
      );
    }

    final existing = await (_database.select(
      _database.learningPlans,
    )..limit(1)).getSingleOrNull();
    if (existing == null) {
      final row = LearningPlanRow(
        id: 'plan.${_uuid.v4()}',
        languageCode: normalizeLanguageCode(normalizedLanguage),
        dailyNewCount: dailyNewCount,
        singleton: 1,
        createdAt: now,
        updatedAt: now,
      );
      await _database.into(_database.learningPlans).insert(row);
      await _replacePlanMaterials(row.id, normalizedMaterials);
      return planFromRow(row, materialIds: normalizedMaterials);
    }

    await (_database.update(
      _database.learningPlans,
    )..where((row) => row.id.equals(existing.id))).write(
      LearningPlansCompanion(
        languageCode: Value(normalizeLanguageCode(normalizedLanguage)),
        dailyNewCount: Value(dailyNewCount),
        updatedAt: Value(now),
      ),
    );
    await _replacePlanMaterials(existing.id, normalizedMaterials);
    return planFromRow(
      LearningPlanRow(
        id: existing.id,
        languageCode: normalizeLanguageCode(normalizedLanguage),
        dailyNewCount: dailyNewCount,
        singleton: 1,
        createdAt: existing.createdAt,
        updatedAt: now,
      ),
      materialIds: normalizedMaterials,
    );
  }

  /// Replaces the material join rows of one plan inside the caller's
  /// transaction.
  Future<void> _replacePlanMaterials(
    String planId,
    List<String> materialIds,
  ) async {
    await (_database.delete(
      _database.learningPlanMaterials,
    )..where((row) => row.planId.equals(planId))).go();
    for (final packId in materialIds) {
      await _database
          .into(_database.learningPlanMaterials)
          .insert(LearningPlanMaterialRow(planId: planId, packId: packId));
    }
  }

  /// Material IDs selected by one plan, sorted by pack ID.
  Future<List<String>> materialIdsForPlan(String planId) async {
    final rows =
        await (_database.select(_database.learningPlanMaterials)
              ..where((row) => row.planId.equals(planId))
              ..orderBy([(row) => OrderingTerm(expression: row.packId)]))
            .get();
    return rows.map((row) => row.packId).toList(growable: false);
  }

  String _requiredText(String value, String name) {
    final normalized = normalizeDisplayText(value);
    if (normalized.isEmpty) {
      throw ArgumentError.value(value, name, 'Must not be empty.');
    }
    return normalized;
  }
}
