import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/application/cloud_voice_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

CloudProviderConfig _asrConfig({
  String id = 'voice-a',
  String baseUrl = 'https://voice.example.com/v1',
  String model = 'whisper-1',
  bool ready = true,
}) {
  return CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.asr,
      id: id,
    ),
    adapterType: CloudAdapterType.openAiTranscription,
    displayName: 'ASR A',
    endpoint: CloudEndpoint(baseUrl: baseUrl, path: 'audio/transcriptions'),
    modelName: model,
    auth: const CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: 'Bearer {{apiKey}}',
    ),
    isReady: ready,
  );
}

CloudProviderConfig _ttsConfig({
  String id = 'tts-a',
  String baseUrl = 'https://tts.example.com/v1',
}) {
  return CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.tts,
      id: id,
    ),
    adapterType: CloudAdapterType.mimoTts,
    displayName: 'TTS A',
    endpoint: CloudEndpoint(baseUrl: baseUrl, path: 'audio/speech'),
    modelName: 'tts-model',
    auth: const CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: 'Bearer {{apiKey}}',
    ),
  );
}

void main() {
  late AppDatabase db;
  late CloudConfigRepository repository;
  late MemorySecureValueStore secure;
  late CloudCredentialStore credentials;
  late CloudVoiceSettingsController asr;
  late CloudVoiceSettingsController tts;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = CloudConfigRepository(
      db,
      now: () => DateTime.utc(2026, 12, 9),
    );
    secure = MemorySecureValueStore();
    credentials = CloudCredentialStore(
      db,
      secureStore: secure,
      repository: () => repository,
    );
    asr = CloudVoiceSettingsController(
      repository: repository,
      credentials: credentials,
      space: SpaceId.guest(),
      modality: AiModality.asr,
    );
    tts = CloudVoiceSettingsController(
      repository: repository,
      credentials: credentials,
      space: SpaceId.guest(),
      modality: AiModality.tts,
    );
  });

  tearDown(() async {
    asr.dispose();
    tts.dispose();
    await db.close();
  });

  test('incomplete voice draft saves without activation or network', () async {
    final saved = await asr.saveDraft(
      _asrConfig(baseUrl: '', model: '', ready: false),
    );

    expect(saved, isNotNull);
    expect(saved!.isReady, isFalse);
    expect(await repository.active(SpaceId.guest(), AiModality.asr), isNull);
    expect(secure.values, isEmpty);
    expect(asr.state.notice, '草稿已保存，尚未启用');
  });

  test('custom voice rejects http before activation', () async {
    final saved = await asr.saveAndActivate(
      _asrConfig(baseUrl: 'http://voice.example.com/v1'),
      apiKey: 'secret',
    );

    expect(saved, isNull);
    expect(await repository.list(SpaceId.guest(), AiModality.asr), isEmpty);
    expect(asr.state.notice, contains('不完整'));
  });

  test('voice activation validates and stores its credential', () async {
    final saved = await asr.saveAndActivate(
      _asrConfig(id: 'voice-secure'),
      apiKey: 'voice-secret',
    );

    expect(saved, isNotNull);
    expect(
      (await repository.active(SpaceId.guest(), AiModality.asr))!.id,
      'voice-secure',
    );
    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(saved!)),
      'voice-secret',
    );
  });

  test('referenced tts destination edit saves a new profile', () async {
    final first = await repository.save(_ttsConfig(id: 'tts-shared'));
    await repository.activate(first.ref);
    await db
        .into(db.chatSessions)
        .insert(
          ChatSessionsCompanion.insert(
            id: 'chat',
            spaceId: SpaceId.guest().value,
            title: 'Chat',
            mode: 'general',
            voiceSnapshotJson: '{}',
            autoPlay: false,
            status: 'active',
            ttsConfigId: const Value('tts-shared'),
            createdAt: DateTime.utc(2026, 12, 9),
            updatedAt: DateTime.utc(2026, 12, 9),
          ),
        );

    final saved = await tts.saveAndActivate(
      _ttsConfig(id: 'tts-shared', baseUrl: 'https://changed.example.com/v1'),
      apiKey: 'new-key',
    );

    expect(saved, isNotNull);
    expect(saved!.id, isNot('tts-shared'));
    expect((await repository.find(first.ref))!.endpoint, first.endpoint);
    expect(
      (await repository.active(SpaceId.guest(), AiModality.tts))!.id,
      saved.id,
    );
  });
  test('voice draft destination change clears the old key', () async {
    await asr.saveAndActivate(_asrConfig(), apiKey: 'old-secret');

    await asr.saveDraft(
      _asrConfig(baseUrl: 'https://moved.example.com/v1', ready: false),
    );

    expect(
      await secure.read(
        CloudCredentialStore.credentialStorageKey(
          SpaceId.guest(),
          AiModality.asr,
          'voice-a',
        ),
      ),
      isNull,
    );

    final enabled = await asr.saveAndActivate(
      _asrConfig(baseUrl: 'https://moved.example.com/v1'),
    );
    expect(enabled, isNull);
    expect(asr.state.notice, contains('凭证'));
  });

  test('voice header auth must reference the stored credential', () async {
    final literal = _asrConfig().copyWith(
      auth: const CloudAuthConfig.header(
        headerName: 'Authorization',
        valueTemplate: 'Bearer literal-secret',
      ),
    );

    final saved = await asr.saveAndActivate(literal, apiKey: 'secret');

    expect(saved, isNull);
    expect(await repository.find(literal.ref), isNull);
    expect(asr.state.notice, contains('不完整'));
  });
}
