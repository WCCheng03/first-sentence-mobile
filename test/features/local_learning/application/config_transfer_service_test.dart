import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_cipher.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';

final DateTime _clockTime = DateTime.utc(2026, 11, 3, 8);

final class _MemorySecureStore implements SecureValueStore {
  final Map<String, String> _values = {};

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }
}

Matcher _serviceException(String code) {
  return isA<ConfigTransferServiceException>().having(
    (error) => error.code,
    'code',
    code,
  );
}

Future<
  ({
    AppDatabase db,
    ConfigTransferService service,
    LlmProviderRepository profiles,
    LlmProviderKeyStore llmKeys,
    MimoKeyStore voiceKeys,
    FishTtsKeyStore fishKeys,
  })
>
_createService() async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final secure = _MemorySecureStore();
  final profiles = LlmProviderRepository(db, now: () => _clockTime);
  final llmKeys = LlmProviderKeyStore(secure);
  final voiceKeys = MimoKeyStore(secure);
  final fishKeys = FishTtsKeyStore(secure);
  final service = ConfigTransferService(
    aiSettings: AiSettingsTransferStore(
      profiles: profiles,
      llmKeys: llmKeys,
      voiceKeys: voiceKeys,
      fishKeys: fishKeys,
    ),
    cipher: ConfigTransferCipher(),
  );
  return (
    db: db,
    service: service,
    profiles: profiles,
    llmKeys: llmKeys,
    voiceKeys: voiceKeys,
    fishKeys: fishKeys,
  );
}

Future<String> _createProfile(LlmProviderRepository profiles) async {
  final profile = await profiles.createProfile(
    SpaceId.guest(),
    const LlmProfileInput(
      displayName: 'OpenAI',
      protocol: LlmProtocol.openAiChatCompletions,
      baseUrl: 'https://api.openai.com',
      endpointPath: 'v1/chat/completions',
      modelId: 'gpt-test',
    ),
    id: 'profile-1',
  );
  return profile.id;
}

void main() {
  test('snapshot envelope round-trips API keys', () async {
    final h = await _createService();
    try {
      final profileId = await _createProfile(h.profiles);
      await h.llmKeys.write(SpaceId.guest(), profileId, 'snapshot-secret');
      await h.fishKeys.write(SpaceId.guest(), 'snapshot-fish-secret');

      final envelopeJson = await h.service.encryptApiKeysForSnapshot(
        SpaceId.guest(),
        password: 'correct horse battery staple',
      );
      final keys = await h.service.decryptApiKeysFromSnapshot(
        envelopeJson,
        password: 'correct horse battery staple',
      );

      expect(keys.llmProfiles[profileId], 'snapshot-secret');
      expect(keys.fishApiKey, 'snapshot-fish-secret');
    } finally {
      await h.db.close();
    }
  });

  test('wrong snapshot password fails before restoring keys', () async {
    final h = await _createService();
    try {
      final envelopeJson = await h.service.encryptApiKeysForSnapshot(
        SpaceId.guest(),
        password: 'correct horse battery staple',
      );

      await expectLater(
        h.service.decryptApiKeysFromSnapshot(
          envelopeJson,
          password: 'wrong password value',
        ),
        throwsA(
          _serviceException(
            ConfigTransferServiceException.apiKeyPasswordInvalidCode,
          ),
        ),
      );
    } finally {
      await h.db.close();
    }
  });

  test('restoreApiKeysForSnapshot writes text, voice, and Fish keys', () async {
    final h = await _createService();
    try {
      final profileId = await _createProfile(h.profiles);

      await h.service.restoreApiKeysForSnapshot(
        SpaceId.guest(),
        keys: TransferApiKeys(
          llmProfiles: {profileId: 'text-secret'},
          fishApiKey: 'fish-secret',
          voiceApiKey: 'voice-secret',
        ),
        mode: TransferConflictMode.replaceCategory,
      );

      expect(await h.llmKeys.read(SpaceId.guest(), profileId), 'text-secret');
      expect(await h.voiceKeys.read(SpaceId.guest()), 'voice-secret');
      expect(await h.fishKeys.read(SpaceId.guest()), 'fish-secret');
    } finally {
      await h.db.close();
    }
  });

  test('snapshot and clear API keys for a space', () async {
    final h = await _createService();
    try {
      final profileId = await _createProfile(h.profiles);
      await h.llmKeys.write(SpaceId.guest(), profileId, 'stale-secret');
      await h.voiceKeys.write(SpaceId.guest(), 'stale-voice');
      await h.fishKeys.write(SpaceId.guest(), 'stale-fish');

      final profileIds = await h.service.snapshotApiKeyProfileIds(
        SpaceId.guest(),
      );
      expect(profileIds, {profileId});

      await h.service.clearApiKeysForSnapshot(
        SpaceId.guest(),
        profileIds: profileIds,
      );

      expect(await h.llmKeys.read(SpaceId.guest(), profileId), isNull);
      expect(await h.voiceKeys.read(SpaceId.guest()), isNull);
      expect(await h.fishKeys.read(SpaceId.guest()), isNull);
    } finally {
      await h.db.close();
    }
  });
}
