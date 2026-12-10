import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/application/cloud_voice_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/tts_usage_defaults_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_asr_model.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/tts_usage_defaults.dart';

import '../../../support/local_ai_fakes.dart';

CloudProviderConfig _unsupportedAsr() {
  return CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.asr,
      id: 'custom-asr',
    ),
    adapterType: CloudAdapterType.openAiTranscription,
    displayName: 'Custom ASR',
    endpoint: const CloudEndpoint(
      baseUrl: 'https://voice.example.com/v1',
      path: 'audio/transcriptions',
    ),
    modelName: 'whisper-1',
    auth: const CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: 'Bearer {{apiKey}}',
    ),
  );
}

CloudProviderConfig _customMimoAsr() {
  return CloudBuiltInConfigs.mimoAsr(SpaceId.guest()).copyWith(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.asr,
      id: 'custom-mimo-asr',
    ),
  );
}

void main() {
  late AppDatabase db;
  late CloudConfigRepository repository;
  late MemorySecureValueStore secure;
  late CloudCredentialStore credentials;
  late TtsUsageDefaultsRepository ttsDefaults;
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
    ttsDefaults = TtsUsageDefaultsRepository(db);
    asr = CloudVoiceSettingsController(
      repository: repository,
      credentials: credentials,
      ttsDefaults: ttsDefaults,
      space: SpaceId.guest(),
      modality: AiModality.asr,
    );
    tts = CloudVoiceSettingsController(
      repository: repository,
      credentials: credentials,
      ttsDefaults: ttsDefaults,
      space: SpaceId.guest(),
      modality: AiModality.tts,
    );
  });

  tearDown(() async {
    asr.dispose();
    tts.dispose();
    await db.close();
  });

  test('load exposes only the fixed product voice providers', () async {
    await repository.save(_unsupportedAsr());

    await asr.load();
    await tts.load();

    expect(
      asr.state.configs.map((config) => config.adapterType),
      <CloudAdapterType>[CloudAdapterType.mimoAsr, CloudAdapterType.fishAsr],
    );
    expect(
      tts.state.configs.map((config) => config.adapterType),
      <CloudAdapterType>[CloudAdapterType.mimoTts, CloudAdapterType.fishTts],
    );
    expect(asr.state.activeId, CloudBuiltInConfigs.mimoAsrId);
  });

  test('built-in ASR activation stores its credential', () async {
    final config = CloudBuiltInConfigs.mimoAsr(SpaceId.guest());

    final saved = await asr.saveAndActivate(config, apiKey: 'mimo-secret');

    expect(saved, isNotNull);
    expect(
      (await repository.active(SpaceId.guest(), AiModality.asr))?.id,
      CloudBuiltInConfigs.mimoAsrId,
    );
    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(saved!)),
      'mimo-secret',
    );
    expect(
      asr.state.credentialReadyIds,
      contains(CloudBuiltInConfigs.mimoAsrId),
    );
  });

  test('unsupported vendor profile cannot be saved', () async {
    final saved = await asr.saveAndActivate(
      _unsupportedAsr(),
      apiKey: 'secret',
    );

    expect(saved, isNull);
    expect(await repository.find(_unsupportedAsr().ref), isNull);
    expect(asr.state.notice, '该语音厂商尚未由当前版本适配');
  });

  test('built-in adapter id must match the canonical profile', () async {
    final saved = await asr.saveAndActivate(
      _customMimoAsr(),
      apiKey: 'mimo-secret',
    );

    expect(saved, isNull);
    expect(await repository.find(_customMimoAsr().ref), isNull);
    expect(asr.state.notice, '该语音厂商尚未由当前版本适配');
  });

  test(
    'activation reports a missing credential without changing default',
    () async {
      await asr.load();

      await asr.activate(CloudBuiltInConfigs.mimoAsrId);

      expect(asr.state.notice, contains('凭证'));
      expect(asr.state.activeId, CloudBuiltInConfigs.mimoAsrId);
    },
  );

  test('Fish TTS credential availability enables explicit copy', () async {
    final fishTts = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    await credentials.write(fishTts, 'fish-tts-key');

    await asr.load();

    expect(asr.state.canCopyFishTtsCredential, isTrue);
  });

  test('Fish ASR requires a typed or explicitly copied key', () async {
    final fishAsr = CloudBuiltInConfigs.fishAsr(SpaceId.guest());

    await asr.load();
    final saved = await asr.saveAndActivate(fishAsr);

    expect(saved, isNull);
    expect(
      (await repository.active(SpaceId.guest(), AiModality.asr))?.id,
      CloudBuiltInConfigs.mimoAsrId,
    );
    expect(asr.state.notice, contains('凭证'));
  });

  test('Fish ASR copy flag stores source key and activates provider', () async {
    final fishTts = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    final fishAsr = CloudBuiltInConfigs.fishAsr(SpaceId.guest());
    await credentials.write(fishTts, 'fish-tts-key');
    await asr.load();

    final saved = await asr.saveAndActivate(fishAsr, copyFishTtsKey: true);

    expect(saved, isNotNull);
    expect(
      (await repository.active(SpaceId.guest(), AiModality.asr))?.id,
      CloudBuiltInConfigs.fishAsrId,
    );
    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(fishAsr)),
      'fish-tts-key',
    );
  });

  test('copy flag explicitly overwrites an existing Fish ASR key', () async {
    final fishTts = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    final fishAsr = CloudBuiltInConfigs.fishAsr(SpaceId.guest());
    await credentials.write(fishTts, 'new-tts-key');
    await credentials.write(fishAsr, 'old-asr-key');
    await asr.load();

    await asr.saveAndActivate(fishAsr, copyFishTtsKey: true);

    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(fishAsr)),
      'new-tts-key',
    );
  });

  test('failed Fish TTS copy rolls back active model change', () async {
    final fishAsr = await repository.save(
      CloudBuiltInConfigs.fishAsr(SpaceId.guest()),
    );
    await credentials.write(fishAsr, 'old-asr-key');
    await repository.activate(fishAsr.ref);
    await asr.load();

    final saved = await asr.saveAndActivate(
      fishAsr.copyWith(modelName: FishAsrModel.transcribe1Pro.wire),
      copyFishTtsKey: true,
    );

    expect(saved, isNull);
    final restored = await repository.find(fishAsr.ref);
    expect(restored!.modelName, FishAsrModel.transcribe2Pro.wire);
    expect(
      (await repository.active(SpaceId.guest(), AiModality.asr))?.modelName,
      FishAsrModel.transcribe2Pro.wire,
    );
    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(restored)),
      'old-asr-key',
    );
  });

  test('typed Fish ASR key wins over copy flag', () async {
    final fishTts = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    final fishAsr = CloudBuiltInConfigs.fishAsr(SpaceId.guest());
    await credentials.write(fishTts, 'tts-source-key');
    await asr.load();

    await asr.saveAndActivate(
      fishAsr,
      apiKey: 'typed-asr-key',
      copyFishTtsKey: true,
    );

    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(fishAsr)),
      'typed-asr-key',
    );
    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(fishTts)),
      'tts-source-key',
    );
  });

  test('later Fish TTS key changes do not update Fish ASR', () async {
    final fishTts = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    final fishAsr = CloudBuiltInConfigs.fishAsr(SpaceId.guest());
    await credentials.write(fishTts, 'initial-key');
    await asr.load();
    await asr.saveAndActivate(fishAsr, copyFishTtsKey: true);

    await credentials.write(fishTts, 'changed-tts-key');

    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(fishAsr)),
      'initial-key',
    );
  });

  test('active Fish ASR without a key stays active after load', () async {
    final fishAsr = await repository.save(
      CloudBuiltInConfigs.fishAsr(SpaceId.guest()),
    );
    await repository.activate(fishAsr.ref);

    await asr.load();

    expect(asr.state.activeId, CloudBuiltInConfigs.fishAsrId);
    expect(
      asr.state.credentialReadyIds,
      isNot(contains(CloudBuiltInConfigs.fishAsrId)),
    );
  });

  test('TTS defaults update independently by purpose', () async {
    final mimo = CloudBuiltInConfigs.mimoTts(SpaceId.guest());
    final fish = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    await credentials.write(mimo, 'mimo-secret');
    await credentials.write(fish, '[密钥]');

    await tts.load();
    await tts.setTtsDefault(CloudTtsUsage.chat, CloudAdapterType.fishTts);

    expect(tts.state.defaultFor(CloudTtsUsage.chat), CloudAdapterType.fishTts);
    expect(tts.state.defaultFor(CloudTtsUsage.pronunciation), isNull);

    await tts.setTtsDefault(
      CloudTtsUsage.pronunciation,
      CloudAdapterType.mimoTts,
    );

    expect(tts.state.defaultFor(CloudTtsUsage.chat), CloudAdapterType.fishTts);
    expect(
      tts.state.defaultFor(CloudTtsUsage.pronunciation),
      CloudAdapterType.mimoTts,
    );
    final stored = await ttsDefaults.read(SpaceId.guest());
    expect(stored.chat, CloudAdapterType.fishTts);
    expect(stored.pronunciation, CloudAdapterType.mimoTts);
  });

  test('credential-less TTS keeps the previous default', () async {
    final mimo = CloudBuiltInConfigs.mimoTts(SpaceId.guest());
    await credentials.write(mimo, 'mimo-secret');
    await ttsDefaults.write(
      SpaceId.guest(),
      CloudTtsUsage.chat,
      CloudAdapterType.mimoTts,
    );
    await tts.load();

    await tts.setTtsDefault(CloudTtsUsage.chat, CloudAdapterType.fishTts);

    expect(tts.state.defaultFor(CloudTtsUsage.chat), CloudAdapterType.mimoTts);
    expect(tts.state.notice, contains('凭证'));
  });
}
