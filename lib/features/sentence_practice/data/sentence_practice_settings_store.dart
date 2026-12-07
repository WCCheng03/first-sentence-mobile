import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/db/app_database.dart';
import '../domain/sentence_practice_models.dart';

/// Persists the last valid sentence-practice choices in local sync state.
class SentencePracticeSettingsStore {
  const SentencePracticeSettingsStore(this._database);

  static const String storageKey = 'learning.sentence_practice.last_config.v1';

  final AppDatabase _database;

  Future<SentencePracticeSettings> read() async {
    try {
      final row = await (_database.select(
        _database.syncState,
      )..where((table) => table.key.equals(storageKey))).getSingleOrNull();
      final value = row?.value;
      if (value == null || value.trim().isEmpty) {
        return SentencePracticeSettings.defaults;
      }
      final decoded = jsonDecode(value);
      if (decoded is! Map) {
        return SentencePracticeSettings.defaults;
      }
      return SentencePracticeSettings.fromJson(
        decoded.map((key, item) => MapEntry(key.toString(), item)),
      );
    } on Object {
      return SentencePracticeSettings.defaults;
    }
  }

  Future<void> write(SentencePracticeSettings settings) async {
    final encoded = jsonEncode(settings.toJson());
    await _database
        .into(_database.syncState)
        .insertOnConflictUpdate(
          SyncStateCompanion.insert(
            key: storageKey,
            value: Value(encoded),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
  }
}
