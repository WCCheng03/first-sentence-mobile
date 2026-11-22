import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';

/// Global "mastered" marks for canonical words.
///
/// A mastered word is excluded from every plan's new-word and review
/// scheduling; unmarking restores its untouched FSRS card data. This store
/// opens no transactions of its own.
class MasteredWordStore {
  MasteredWordStore(this._database);

  final AppDatabase _database;

  Future<Set<String>> masteredWordKeys() async {
    final rows = await _database.select(_database.masteredWords).get();
    return rows.map((row) => row.canonicalWordKey).toSet();
  }

  Future<bool> isMastered(String canonicalWordKey) async {
    final row =
        await (_database.select(_database.masteredWords)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey)))
            .getSingleOrNull();
    return row != null;
  }

  Future<void> markMastered({
    required String canonicalWordKey,
    required String languageCode,
    required DateTime masteredAt,
  }) async {
    final existing =
        await (_database.select(_database.masteredWords)
              ..where((row) => row.canonicalWordKey.equals(canonicalWordKey)))
            .getSingleOrNull();
    if (existing != null) return;
    await _database
        .into(_database.masteredWords)
        .insert(
          MasteredWordsCompanion.insert(
            canonicalWordKey: canonicalWordKey,
            languageCode: languageCode,
            masteredAt: masteredAt,
          ),
          mode: InsertMode.insertOrIgnore,
        );
  }

  Future<void> unmarkMastered(String canonicalWordKey) async {
    await (_database.delete(
      _database.masteredWords,
    )..where((row) => row.canonicalWordKey.equals(canonicalWordKey))).go();
  }
}
