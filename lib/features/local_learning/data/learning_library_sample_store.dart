import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_errors.dart';
import '../domain/content_codec.dart';
import '../domain/generated_questions.dart';
import '../domain/learning_models.dart';
import 'learning_library_catalog_store.dart';
import 'learning_library_models.dart';
import 'learning_library_source_store.dart';

/// First-launch bundled-resource seeding and the one-time seed markers. Opens
/// no transactions of its own.
class LearningLibrarySampleStore {
  LearningLibrarySampleStore(
    this._database,
    this._clock,
    this._sources,
    this._catalog,
  );

  final AppDatabase _database;
  final LearningClock _clock;
  final LearningLibrarySourceStore _sources;
  final LearningLibraryCatalogStore _catalog;

  /// Whether the legacy bundled sample and default plan were seeded once.
  Future<bool> hasInitialSampleSeeded() => _hasMarker(initialSampleSeededKey);

  /// Persists the legacy seed marker idempotently.
  Future<void> markInitialSampleSeeded() => _markMarker(initialSampleSeededKey);

  /// Whether the first bundled-resource batch was seeded once.
  Future<bool> hasLegacyBundledResourcesSeeded() =>
      _hasMarker(bundledResourcesSeededV1Key);

  /// Whether the current bundled learning resources were seeded once.
  ///
  /// Backup restore intentionally preserves this row so a restored empty or
  /// custom library is never re-seeded on the next bootstrap.
  Future<bool> hasBundledResourcesSeeded() =>
      _hasMarker(bundledResourcesSeededKey);

  /// Persists the bundled-resource seed marker idempotently.
  Future<void> markBundledResourcesSeeded() =>
      _markMarker(bundledResourcesSeededKey);

  /// Bundled source IDs explicitly deleted by the user.
  Future<Set<String>> dismissedBundledResourceIds() async {
    final rows =
        await (_database.select(_database.syncState)..where(
              (table) => table.key.like('$bundledResourceDismissedKeyPrefix%'),
            ))
            .get();
    return {
      for (final row in rows)
        if (row.key.startsWith(bundledResourceDismissedKeyPrefix))
          row.key.substring(bundledResourceDismissedKeyPrefix.length),
    };
  }

  /// Remembers an explicit deletion so bootstrap does not reinstall it.
  Future<void> markBundledResourceDismissed(String packId) =>
      _markMarker(bundledResourceDismissedKey(packId));

  /// Clears every bundled-resource dismissal so they can be installed again.
  Future<void> clearBundledResourceDismissals() async {
    await (_database.delete(_database.syncState)..where(
          (table) => table.key.like('$bundledResourceDismissedKeyPrefix%'),
        ))
        .go();
  }

  /// Installs or repairs one legacy bundled sample inside the caller's
  /// transaction.
  Future<void> ensureWithinTransaction({
    required LearningPack samplePack,
    required bool forceReplace,
  }) => ensureManyWithinTransaction(
    samplePacks: [samplePack],
    forceReplace: forceReplace,
  );

  /// Installs or repairs the bundled resources inside the caller's transaction.
  ///
  /// Every pack must use a reserved `builtin.` ID. Existing user-authored packs
  /// with the same ID are never overwritten.
  Future<void> ensureManyWithinTransaction({
    required List<LearningPack> samplePacks,
    required bool forceReplace,
    Map<String, List<LearningWord>>? generatedWordsByPack,
  }) async {
    if (samplePacks.isEmpty) return;

    final ids = <String>{};
    for (final pack in samplePacks) {
      if (!isBundledLearningPackId(pack.id)) {
        throw ArgumentError.value(
          pack.id,
          'samplePacks',
          'Bundled resources must use a reserved source ID.',
        );
      }
      if (!ids.add(pack.id)) {
        throw ArgumentError.value(
          pack.id,
          'samplePacks',
          'Bundled resource IDs must be unique.',
        );
      }
    }

    final rows = await _database.select(_database.learningPacks).get();
    final existingById = {for (final row in rows) row.id: row};
    final newPackCount = samplePacks
        .where((pack) => !existingById.containsKey(pack.id))
        .length;
    if (rows.length + newPackCount > maxLearningPacks) {
      throw const LearningFormatException([
        LearningValidationError(
          path: 'packs',
          message: 'The import would exceed the local library limits.',
        ),
      ]);
    }

    final now = _clock.nowUtc();
    var changed = false;
    for (final pack in samplePacks) {
      final existing = existingById[pack.id];
      if (existing != null && !existing.isBuiltin) {
        throw StateError(
          'The reserved built-in source ID is occupied by a user source.',
        );
      }
      if (existing != null &&
          existing.contentHash == pack.contentHash &&
          !forceReplace) {
        continue;
      }

      if (existing != null) {
        await _sources.deleteSourceWords(existing.id);
      }
      await _sources.writeSource(
        pack: pack,
        targetId: pack.id,
        existing: existing,
        isBuiltin: true,
        now: now,
        persistedWords:
            generatedWordsByPack?[pack.id] ??
            generateQuestionsForPack(pack).words,
      );
      changed = true;
    }

    if (changed) {
      await _catalog.rebuildCatalog();
    }
  }

  Future<bool> _hasMarker(String key) async {
    final row = await (_database.select(
      _database.syncState,
    )..where((table) => table.key.equals(key))).getSingleOrNull();
    return row != null;
  }

  Future<void> _markMarker(String key) async {
    await _database
        .into(_database.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: key,
            value: const Value('done'),
            updatedAt: Value(_clock.nowUtc()),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }
}
