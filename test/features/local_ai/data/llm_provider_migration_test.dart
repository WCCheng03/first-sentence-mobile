import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_migration.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_service_config.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

/// Counts secure reads so a test can prove the completion marker short-circuits
/// before the legacy key is touched.
class _CountingSecureValueStore implements SecureValueStore {
  _CountingSecureValueStore(this._inner);

  final MemorySecureValueStore _inner;
  int reads = 0;

  @override
  Future<String?> read(String key) async {
    reads++;
    return _inner.read(key);
  }

  @override
  Future<void> write(String key, String value) => _inner.write(key, value);

  @override
  Future<void> delete(String key) => _inner.delete(key);
}

void main() {
  late AppDatabase db;
  late LlmProviderRepository repo;
  late MemorySecureValueStore secure;
  late LlmProviderKeyStore llmKeys;
  late MimoKeyStore voiceKeys;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repo = LlmProviderRepository(db, now: () => DateTime.utc(2026, 10, 24, 12));
    secure = MemorySecureValueStore();
    llmKeys = LlmProviderKeyStore(secure);
    voiceKeys = MimoKeyStore(secure);
  });

  tearDown(() async {
    await db.close();
  });

  LlmProviderMigration buildMigration({SecureValueStore? store}) {
    final target = store ?? secure;
    return LlmProviderMigration(
      db: db,
      repository: repo,
      llmKeys: LlmProviderKeyStore(target),
      voiceKeys: MimoKeyStore(target),
      secure: target,
    );
  }

  Future<bool> markerPresent(SpaceId space) async {
    final row =
        await (db.select(db.syncState)..where(
              (table) =>
                  table.key.equals(LlmProviderMigration.markerKey(space)),
            ))
            .getSingleOrNull();
    return row != null;
  }

  test('migrates legacy key to text profile and voice key', () async {
    secure.values['mimo_api_key:guest'] = 'legacy-key';

    await buildMigration().run(SpaceId.guest());

    final active = await repo.activeProfile(SpaceId.guest());
    expect(active?.protocol, LlmProtocol.openAiChatCompletions);
    expect(active?.displayName, 'MiMo（迁移）');
    expect(active?.baseUrl, mimoServiceBaseUrl);
    expect(active?.endpointPath, 'chat/completions');
    expect(active?.modelId, mimoLegacyModel);
    expect(active?.authHeaderName, 'Authorization');
    expect(active?.authValueTemplate, 'Bearer {{apiKey}}');
    expect(active?.maxOutputTokens, defaultMaxOutputTokens);
    expect(await llmKeys.read(SpaceId.guest(), active!.id), 'legacy-key');
    expect(await voiceKeys.read(SpaceId.guest()), 'legacy-key');
    expect(secure.values.containsKey('mimo_api_key:guest'), isFalse);
    expect(await markerPresent(SpaceId.guest()), isTrue);
  });

  test('the migrated profile id is stable and space scoped', () async {
    final guest = migrationProfileId(SpaceId.guest());
    expect(guest, migrationProfileId(SpaceId.guest()));
    expect(guest, isNot(migrationProfileId(SpaceId.forUser(7))));
    expect(int.parse(guest[14], radix: 16), 5);
  });

  test('a taken display name gets a deterministic suffix', () async {
    secure.values['mimo_api_key:guest'] = 'legacy-key';
    await repo.createProfile(
      SpaceId.guest(),
      const LlmProfileInput(
        displayName: 'MiMo（迁移）',
        protocol: LlmProtocol.openAiChatCompletions,
        baseUrl: 'https://api.example.com/v1',
        endpointPath: 'chat/completions',
        modelId: 'other-model',
      ),
    );

    await buildMigration().run(SpaceId.guest());

    final migrated = await repo.findProfile(
      SpaceId.guest(),
      migrationProfileId(SpaceId.guest()),
    );
    expect(migrated, isNotNull);
    expect(migrated!.displayName, startsWith('MiMo（迁移）'));
    expect(migrated.displayName, isNot('MiMo（迁移）'));
    expect(migrated.displayName.length, lessThanOrEqualTo(40));
    expect(await repo.listProfiles(SpaceId.guest()), hasLength(2));
  });

  test(
    'migration is idempotent and does not override an existing voice key',
    () async {
      secure.values['mimo_api_key:guest'] = 'legacy-key';
      await voiceKeys.write(SpaceId.guest(), 'existing-voice');

      final migration = buildMigration();
      await migration.run(SpaceId.guest());
      await migration.run(SpaceId.guest());

      expect((await repo.listProfiles(SpaceId.guest())).length, 1);
      expect(await voiceKeys.read(SpaceId.guest()), 'existing-voice');
      expect(
        await llmKeys.read(
          SpaceId.guest(),
          migrationProfileId(SpaceId.guest()),
        ),
        'legacy-key',
      );
    },
  );

  test(
    'partial secure write failure retries with the same profile id',
    () async {
      secure.values['mimo_api_key:guest'] = 'legacy-key';
      secure.failWrites = true;
      await expectLater(
        buildMigration().run(SpaceId.guest()),
        throwsA(anything),
      );
      expect(await markerPresent(SpaceId.guest()), isFalse);

      secure.failWrites = false;
      await buildMigration().run(SpaceId.guest());

      final profiles = await repo.listProfiles(SpaceId.guest());
      expect(profiles, hasLength(1));
      expect(profiles.single.id, migrationProfileId(SpaceId.guest()));
      expect(await voiceKeys.read(SpaceId.guest()), 'legacy-key');
    },
  );

  test('without a legacy key only the marker is written', () async {
    await buildMigration().run(SpaceId.guest());

    expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
    expect(await markerPresent(SpaceId.guest()), isTrue);
    expect(await voiceKeys.read(SpaceId.guest()), isNull);
  });

  test('the marker short-circuits before the legacy key is read', () async {
    secure.values['mimo_api_key:guest'] = 'legacy-key';
    await (db
        .into(db.syncState)
        .insert(
          SyncStateCompanion.insert(
            key: LlmProviderMigration.markerKey(SpaceId.guest()),
            value: const Value('done'),
          ),
          mode: InsertMode.insertOrIgnore,
        ));
    final counting = _CountingSecureValueStore(secure);

    await buildMigration(store: counting).run(SpaceId.guest());

    expect(counting.reads, 0);
    expect(secure.values['mimo_api_key:guest'], 'legacy-key');
    expect(await repo.listProfiles(SpaceId.guest()), isEmpty);
  });

  test('an existing active profile is never replaced', () async {
    secure.values['mimo_api_key:guest'] = 'legacy-key';
    final existing = await repo.createProfile(
      SpaceId.guest(),
      const LlmProfileInput(
        displayName: 'Already here',
        protocol: LlmProtocol.openAiChatCompletions,
        baseUrl: 'https://api.example.com/v1',
        endpointPath: 'chat/completions',
        modelId: 'other-model',
      ),
    );

    await buildMigration().run(SpaceId.guest());

    expect((await repo.activeProfile(SpaceId.guest()))?.id, existing.id);
    expect(
      await repo.findProfile(
        SpaceId.guest(),
        migrationProfileId(SpaceId.guest()),
      ),
      isNotNull,
    );
  });

  test('deleting the legacy key is best effort', () async {
    secure.values['mimo_api_key:guest'] = 'legacy-key';
    secure.failDeletes = true;

    await buildMigration().run(SpaceId.guest());

    expect(await markerPresent(SpaceId.guest()), isTrue);
    expect(await voiceKeys.read(SpaceId.guest()), 'legacy-key');
    expect(secure.values['mimo_api_key:guest'], 'legacy-key');
  });
}
