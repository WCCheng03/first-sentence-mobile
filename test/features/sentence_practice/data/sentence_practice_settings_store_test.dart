import 'dart:convert';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_device_preferences.dart';
import 'package:first_sentence_mobile/features/sentence_practice/data/sentence_practice_settings_store.dart';
import 'package:first_sentence_mobile/features/sentence_practice/domain/sentence_practice_models.dart';
import 'package:flutter_test/flutter_test.dart';

const String _settingsKey = 'learning.sentence_practice.last_config.v1';

void main() {
  late AppDatabase db;
  late SentencePracticeSettingsStore store;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = SentencePracticeSettingsStore(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('settings round-trip without persisting override language', () async {
    await _writeSyncValue(
      db,
      _settingsKey,
      '{"exerciseMode":"mixed","topic":"旅行","difficulty":"B1","questionCount":7}',
    );

    final settings = await store.read();
    await store.write(settings);
    final raw = await _syncValue(db, _settingsKey);

    expect(settings.topic, '旅行');
    expect(settings.exerciseMode, SentencePracticeExerciseMode.mixed);
    expect(settings.difficulty, SentencePracticeDifficulty.b1);
    expect(raw, isNotNull);
    expect(raw, isNot(contains('languageCode')));
    final decoded = jsonDecode(raw!) as Map<String, Object?>;
    expect(decoded.keys.toSet(), {'exerciseMode', 'topic', 'difficulty'});
  });

  test('invalid settings JSON falls back to defaults', () async {
    await _writeSyncValue(db, _settingsKey, '{"questionCount":999}');

    expect(await store.read(), const SentencePracticeSettings());
  });

  test(
    'privacy acknowledgement stays outside sync_state and snapshots',
    () async {
      final secure = _MemorySecureValueStore();
      final preferences = SentencePracticeDevicePreferences(secure);

      expect(await preferences.hasAcknowledgedPrivacyNotice(), isFalse);
      await preferences.acknowledgePrivacyNotice();
      expect(await preferences.hasAcknowledgedPrivacyNotice(), isTrue);
      expect(secure.values.keys, ['sentence_practice.privacy_notice_seen.v1']);
      expect(await db.select(db.syncState).get(), isEmpty);
    },
  );
}

Future<String?> _syncValue(AppDatabase db, String key) async {
  final row = await (db.select(
    db.syncState,
  )..where((row) => row.key.equals(key))).getSingleOrNull();
  return row?.value;
}

Future<void> _writeSyncValue(AppDatabase db, String key, String value) async {
  await db
      .into(db.syncState)
      .insertOnConflictUpdate(
        SyncStateCompanion.insert(
          key: key,
          value: drift.Value(value),
          updatedAt: drift.Value(DateTime.now().toUtc()),
        ),
      );
}

class _MemorySecureValueStore implements SecureValueStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }
}
