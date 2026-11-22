import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/learning_clock.dart';
import '../domain/learning_errors.dart';
import '../domain/content_codec.dart';
import '../domain/learning_models.dart';
import 'learning_library_catalog_store.dart';
import 'learning_library_models.dart';
import 'learning_library_source_store.dart';

/// First-launch sample seeding and the one-time seed marker. Opens no
/// transactions of its own.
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

  /// Whether the bundled sample and default plan were seeded once.
  ///
  /// Backup restore intentionally preserves this row so a restored empty or
  /// custom library is never re-seeded on the next bootstrap.
  Future<bool> hasInitialSampleSeeded() async {
    final row =
        await (_database.select(_database.syncState)
              ..where((table) => table.key.equals(initialSampleSeededKey)))
            .getSingleOrNull();
    return row != null;
  }

  /// Persists the one-time seed marker idempotently.
  Future<void> markInitialSampleSeeded() async {
    await _database
        .into(_database.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: initialSampleSeededKey,
            value: const Value('done'),
            updatedAt: Value(_clock.nowUtc()),
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  /// Installs or repairs the bundled sample inside the caller's transaction.
  Future<void> ensureWithinTransaction({
    required LearningPack samplePack,
    required bool forceReplace,
  }) async {
    final now = _clock.nowUtc();
    final existing = await (_database.select(
      _database.learningPacks,
    )..where((row) => row.id.equals(builtinSamplePackId))).getSingleOrNull();
    if (existing != null && !existing.isBuiltin) {
      throw StateError(
        'The reserved built-in sample ID is occupied by a user source.',
      );
    }
    if (existing != null &&
        existing.contentHash == samplePack.contentHash &&
        !forceReplace) {
      return;
    }
    if (existing == null) {
      final count = await _database
          .customSelect('SELECT COUNT(*) AS item_count FROM learning_packs')
          .getSingle()
          .then((row) => row.read<int>('item_count'));
      if (count >= maxLearningPacks) {
        throw const LearningFormatException([
          LearningValidationError(
            path: 'packs',
            message: 'The import would exceed the local library limits.',
          ),
        ]);
      }
    }

    if (existing != null) {
      await _sources.deleteSourceWords(existing.id);
    }
    await _sources.writeSource(
      pack: samplePack,
      targetId: samplePack.id,
      existing: existing,
      isBuiltin: true,
      now: now,
    );
    await _catalog.rebuildCatalog();
  }
}
