import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../support/local_ai_fakes.dart';

void main() {
  test('credential migration resumes without replacing edited slots', () async {
    final backend = MemorySecureValueStore({
      'mimo_voice_api_key:guest': 'mimo-secret',
      'fish_tts_api_key:guest': 'fish-secret',
    });
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final store = CloudCredentialStore(db, secureStore: backend);
    await store.ensureBuiltIns(SpaceId.guest());

    backend.values[CloudCredentialStore.migrationClaimKey(
          SpaceId.guest(),
          AiModality.asr,
          CloudBuiltInConfigs.mimoAsrId,
        )] =
        'claimed';
    backend.values[CloudCredentialStore.credentialStorageKey(
          SpaceId.guest(),
          AiModality.asr,
          CloudBuiltInConfigs.mimoAsrId,
        )] =
        'user-edited';

    await store.migrateLegacyVoiceCredentials(SpaceId.guest());

    expect(
      backend.values[CloudCredentialStore.credentialStorageKey(
        SpaceId.guest(),
        AiModality.asr,
        CloudBuiltInConfigs.mimoAsrId,
      )],
      'user-edited',
    );
    expect(
      backend.values[CloudCredentialStore.credentialStorageKey(
        SpaceId.guest(),
        AiModality.tts,
        CloudBuiltInConfigs.mimoTtsId,
      )],
      'mimo-secret',
    );
    expect(
      backend.values[CloudCredentialStore.credentialStorageKey(
        SpaceId.guest(),
        AiModality.tts,
        CloudBuiltInConfigs.fishTtsId,
      )],
      'fish-secret',
    );
  });

  test(
    'claimed but cleared slot is not restored from the legacy value',
    () async {
      final backend = MemorySecureValueStore({
        'mimo_voice_api_key:guest': 'legacy-mimo',
      });
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final store = CloudCredentialStore(db, secureStore: backend);
      await store.ensureBuiltIns(SpaceId.guest());
      backend.values[CloudCredentialStore.migrationClaimKey(
            SpaceId.guest(),
            AiModality.tts,
            CloudBuiltInConfigs.mimoTtsId,
          )] =
          'claimed';

      await store.migrateLegacyVoiceCredentials(SpaceId.guest());

      expect(
        backend.values[CloudCredentialStore.credentialStorageKey(
          SpaceId.guest(),
          AiModality.tts,
          CloudBuiltInConfigs.mimoTtsId,
        )],
        isNull,
      );
      expect(
        backend.values[CloudCredentialStore.migrationDoneKey(
          SpaceId.guest(),
          AiModality.tts,
          CloudBuiltInConfigs.mimoTtsId,
        )],
        isNotNull,
      );
    },
  );

  test('credential reads reject a changed destination', () async {
    final backend = MemorySecureValueStore();
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final store = CloudCredentialStore(db, secureStore: backend);
    await store.ensureBuiltIns(SpaceId.guest());
    final before = await store.findBuiltIn(
      SpaceId.guest(),
      AiModality.asr,
      CloudBuiltInConfigs.mimoAsrId,
    );
    final snapshot = CloudEngineSnapshot.fromConfig(before!);
    await store.write(before, 'voice-key');
    await store.saveForTesting(
      before.copyWith(
        endpoint: const CloudEndpoint(
          baseUrl: 'https://changed.example.com/v1',
          path: 'chat/completions',
        ),
      ),
    );

    await expectLater(
      store.readFor(snapshot),
      throwsA(isA<CloudCredentialTargetMismatchException>()),
    );
  });
}
