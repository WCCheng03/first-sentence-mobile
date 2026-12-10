import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_providers.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_service.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_asr_model.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../../../support/local_ai_fakes.dart';

final class _CapturingSnapshotGateway implements SnapshotFileGateway {
  Uint8List? sharedBytes;

  @override
  Future<PickedDeviceFile?> pickSqliteFile() async => null;

  @override
  Future<void> shareSqliteFile({
    required String fileName,
    required Uint8List bytes,
  }) async {
    sharedBytes = bytes;
  }
}

final DateTime _restoreClock = DateTime.utc(2026, 12, 9, 9);

CloudProviderConfig _llmConfig({
  required String baseUrl,
  String authTemplate = 'Bearer {{apiKey}}',
  String model = 'gpt-test',
}) {
  return CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.llm,
      id: 'shared-llm',
    ),
    adapterType: CloudAdapterType.openAiChatCompletions,
    displayName: 'Shared LLM',
    endpoint: CloudEndpoint(baseUrl: baseUrl, path: 'v1/chat/completions'),
    modelName: model,
    auth: CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: authTemplate,
    ),
  );
}

CloudProviderConfig _ttsConfig({required String baseUrl}) {
  return CloudProviderConfig(
    ref: CloudConfigRef(
      space: SpaceId.guest(),
      modality: AiModality.tts,
      id: 'shared-tts',
    ),
    adapterType: CloudAdapterType.mimoTts,
    displayName: 'Shared TTS',
    endpoint: CloudEndpoint(baseUrl: baseUrl, path: 'audio/speech'),
    modelName: 'tts-test',
    auth: const CloudAuthConfig.header(
      headerName: 'Authorization',
      valueTemplate: 'Bearer {{apiKey}}',
    ),
  );
}

Future<void> _insertTtsChatReference(
  AppDatabase db,
  CloudProviderConfig config,
) {
  return db
      .into(db.chatSessions)
      .insert(
        ChatSessionsCompanion.insert(
          id: 'local-tts-chat',
          spaceId: config.space.value,
          title: 'Local TTS chat',
          mode: 'general',
          voiceSnapshotJson: '{}',
          autoPlay: true,
          status: 'active',
          ttsConfigId: Value(config.id),
          ttsSnapshotJson: Value(
            jsonEncode(CloudEngineSnapshot.fromConfig(config).toJson()),
          ),
          createdAt: _restoreClock,
          updatedAt: _restoreClock,
        ),
      );
}

Future<void> _insertChatReference(AppDatabase db, CloudProviderConfig config) {
  return db
      .into(db.chatSessions)
      .insert(
        ChatSessionsCompanion.insert(
          id: 'local-chat',
          spaceId: config.space.value,
          title: 'Local chat',
          mode: 'general',
          voiceSnapshotJson: '{}',
          autoPlay: true,
          status: 'active',
          llmConfigId: Value(config.id),
          llmSnapshotJson: Value(
            jsonEncode(CloudEngineSnapshot.fromConfig(config).toJson()),
          ),
          createdAt: _restoreClock,
          updatedAt: _restoreClock,
        ),
      );
}

Future<({Uint8List bytes, TransferApiKeys keys})> _exportAiSnapshot({
  required CloudProviderConfig config,
  required String sourceCredential,
  String? legacyVoiceCredential,
  String? legacyFishCredential,
}) async {
  final source = AppDatabase.forTesting(NativeDatabase.memory());
  final secure = MemorySecureValueStore();
  final repository = CloudConfigRepository(source, now: () => _restoreClock);
  final credentials = CloudCredentialStore(
    source,
    secureStore: secure,
    repository: () => repository,
  );
  try {
    final saved = await repository.save(config);
    await repository.activate(saved.ref);
    await credentials.write(saved, sourceCredential);
    if (legacyVoiceCredential != null) {
      await MimoKeyStore(secure).write(config.space, legacyVoiceCredential);
    }
    if (legacyFishCredential != null) {
      await FishTtsKeyStore(secure).write(config.space, legacyFishCredential);
    }
    final keys = await AiSettingsTransferStore(
      profiles: LlmProviderRepository(source, now: () => _restoreClock),
      llmKeys: LlmProviderKeyStore(secure),
      voiceKeys: MimoKeyStore(secure),
      fishKeys: FishTtsKeyStore(secure),
      cloudConfigs: repository,
      cloudCredentials: credentials,
    ).readApiKeys(config.space);
    final gateway = _CapturingSnapshotGateway();
    await DatabaseSnapshotService(
      database: source,
      gateway: gateway,
    ).exportPartialSnapshot({SnapshotSection.aiServices});
    return (bytes: gateway.sharedBytes!, keys: keys);
  } finally {
    await source.close();
  }
}

Future<
  ({
    AppDatabase db,
    CloudConfigRepository repository,
    CloudCredentialStore credentials,
    MemorySecureValueStore secure,
    LlmProviderKeyStore llmKeys,
    AiSettingsTransferStore transfer,
  })
>
_createLiveAiTarget() async {
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final secure = MemorySecureValueStore();
  final repository = CloudConfigRepository(db, now: () => _restoreClock);
  final credentials = CloudCredentialStore(
    db,
    secureStore: secure,
    repository: () => repository,
  );
  final llmKeys = LlmProviderKeyStore(secure);
  final transfer = AiSettingsTransferStore(
    profiles: LlmProviderRepository(db, now: () => _restoreClock),
    llmKeys: llmKeys,
    voiceKeys: MimoKeyStore(secure),
    fishKeys: FishTtsKeyStore(secure),
    cloudConfigs: repository,
    cloudCredentials: credentials,
  );
  return (
    db: db,
    repository: repository,
    credentials: credentials,
    secure: secure,
    llmKeys: llmKeys,
    transfer: transfer,
  );
}

Future<Uint8List> _asLegacyAiSnapshot(Uint8List bytes) async {
  final directory = await Directory.systemTemp.createTemp('legacy-ai-');
  try {
    final file = File('${directory.path}/snapshot.sqlite')
      ..writeAsBytesSync(bytes);
    final snapshot = sqlite3.open(file.path);
    try {
      snapshot.execute('DROP TABLE voice_provider_profiles');
      snapshot.execute('DROP TABLE cloud_active_providers');
      snapshot.execute('PRAGMA user_version = 23');
    } finally {
      snapshot.close();
    }
    return file.readAsBytesSync();
  } finally {
    await directory.delete(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DB snapshot round trip restores model, voice, and Fish keys', () async {
    final databaseFile = await resolveDatabaseFile();
    await databaseFile.parent.create(recursive: true);
    for (final file in [databaseFile, File('${databaseFile.path}.backup')]) {
      if (await file.exists()) await file.delete();
    }

    final secure = MemorySecureValueStore();
    final gateway = _CapturingSnapshotGateway();
    final container = ProviderContainer(
      overrides: [
        secureValueStoreProvider.overrideWithValue(secure),
        snapshotFileGatewayProvider.overrideWithValue(gateway),
      ],
    );
    addTearDown(() async {
      container.dispose();
      for (final file in [databaseFile, File('${databaseFile.path}.backup')]) {
        if (await file.exists()) await file.delete();
      }
    });

    final database = container.read(appDatabaseProvider);
    final profile = await LlmProviderRepository(database).createProfile(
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
    final llmKeys = LlmProviderKeyStore(secure);
    final voiceKeys = MimoKeyStore(secure);
    final fishKeys = FishTtsKeyStore(secure);
    await llmKeys.write(SpaceId.guest(), profile.id, 'model-secret');
    await voiceKeys.write(SpaceId.guest(), 'voice-secret');
    await fishKeys.write(SpaceId.guest(), 'fish-secret');

    const password = 'correct horse battery staple';
    final configService = container.read(configTransferServiceProvider);
    final envelopeJson = await configService.encryptApiKeysForSnapshot(
      SpaceId.guest(),
      password: password,
    );
    final snapshotService = container.read(databaseSnapshotServiceProvider);
    await snapshotService.exportSnapshot(
      encryptedApiKeyEnvelopeJson: envelopeJson,
    );
    final snapshotBytes = gateway.sharedBytes!;
    final preview = await snapshotService.inspectSnapshot(
      snapshotBytes,
      currentSchemaVersion: database.schemaVersion,
    );
    expect(preview.hasEncryptedApiKeys, isTrue);

    secure.values.clear();
    await database.close();
    final sanitized = await snapshotService.withoutTransferApiKeys(
      snapshotBytes,
    );
    await snapshotService.replaceDatabaseFile(sanitized);
    container.invalidate(appDatabaseProvider);
    container.invalidate(configTransferServiceProvider);

    final restoredService = container.read(configTransferServiceProvider);
    final restoredKeys = await restoredService.decryptApiKeysFromSnapshot(
      preview.encryptedApiKeyEnvelopeJson!,
      password: password,
    );
    await restoredService.restoreApiKeysForSnapshot(
      SpaceId.guest(),
      keys: restoredKeys,
      mode: TransferConflictMode.replaceCategory,
    );

    expect(await llmKeys.read(SpaceId.guest(), 'profile-1'), 'model-secret');
    expect(await voiceKeys.read(SpaceId.guest()), 'voice-secret');
    expect(await fishKeys.read(SpaceId.guest()), 'fish-secret');
    await container.read(configTransferPostImportRefreshProvider)();
    expect(
      await container.read(llmTextReadinessProvider(SpaceId.guest()).future),
      LlmTextReadiness.ready,
    );
    final settingsSubscription = container.listen(
      llmSettingsControllerProvider(SpaceId.guest()),
      (_, __) {},
      fireImmediately: true,
    );
    final settingsController = container.read(
      llmSettingsControllerProvider(SpaceId.guest()).notifier,
    );
    await settingsController.load();
    final keySubscription = container.listen(
      mimoVoiceKeyControllerProvider(SpaceId.guest()),
      (_, __) {},
      fireImmediately: true,
    );
    final keyController = container.read(
      mimoVoiceKeyControllerProvider(SpaceId.guest()).notifier,
    );
    await keyController.load();
    expect(
      container.read(mimoVoiceKeyControllerProvider(SpaceId.guest())).usable,
      isTrue,
    );
    keySubscription.close();
    settingsSubscription.close();
  });

  test('Fish ASR model, active state, and key round-trip', () async {
    final sourceRef = CloudBuiltInConfigs.fishAsr(
      SpaceId.guest(),
      model: FishAsrModel.transcribe1Pro,
    );
    final snapshot = await _exportAiSnapshot(
      config: sourceRef,
      sourceCredential: 'fish-asr-secret',
    );
    final target = await _createLiveAiTarget();
    try {
      final result = await DatabaseSnapshotService(
        database: target.db,
        gateway: _CapturingSnapshotGateway(),
      ).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});
      final restored = await target.repository.find(sourceRef.ref);
      expect(restored!.modelName, FishAsrModel.transcribe1Pro.wire);
      expect(result!.importedRefMap.keys, contains(sourceRef.ref));
      expect(
        (await target.repository.active(SpaceId.guest(), AiModality.asr))!.id,
        sourceRef.id,
      );

      await target.transfer.restoreApiKeys(
        space: SpaceId.guest(),
        keys: snapshot.keys,
        mode: TransferConflictMode.replaceCategory,
        configResult: result,
      );

      expect(
        await target.credentials.readFor(
          CloudEngineSnapshot.fromConfig(restored),
        ),
        'fish-asr-secret',
      );
    } finally {
      await target.db.close();
    }
  });

  test('Fish ASR import without key stays active and unconfigured', () async {
    final source = CloudBuiltInConfigs.fishAsr(SpaceId.guest());
    final snapshot = await _exportAiSnapshot(
      config: source,
      sourceCredential: 'fish-asr-secret',
    );
    final target = await _createLiveAiTarget();
    try {
      final result = await DatabaseSnapshotService(
        database: target.db,
        gateway: _CapturingSnapshotGateway(),
      ).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});
      final restored = await target.repository.find(source.ref);

      expect(restored, isNotNull);
      expect(result!.importedRefMap.keys, contains(source.ref));
      expect(
        (await target.repository.active(SpaceId.guest(), AiModality.asr))!.id,
        source.id,
      );
      expect(
        await target.credentials.readFor(
          CloudEngineSnapshot.fromConfig(restored!),
        ),
        isNull,
      );
    } finally {
      await target.db.close();
    }
  });
  test(
    'ai-only replacement keeps credential for retained referenced profile',
    () async {
      final sourceConfig = _llmConfig(baseUrl: 'https://new.example.com');
      final snapshot = await _exportAiSnapshot(
        config: sourceConfig,
        sourceCredential: 'incoming-key',
      );
      final target = await _createLiveAiTarget();
      try {
        final localConfig = await target.repository.save(
          _llmConfig(baseUrl: 'https://old.example.com'),
        );
        await target.repository.activate(localConfig.ref);
        await _insertChatReference(target.db, localConfig);
        await target.llmKeys.write(
          localConfig.space,
          localConfig.id,
          'local-key',
        );

        final result = await DatabaseSnapshotService(
          database: target.db,
          gateway: _CapturingSnapshotGateway(),
          newId: () => 'remapped',
        ).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});

        expect(result, isNotNull);
        final sourceRef = sourceConfig.ref;
        final mappedRef = result!.importedRefMap[sourceRef]!;
        expect(mappedRef.id, isNot(sourceRef.id));
        expect(result.retainedRefs, contains(sourceRef));

        final retained = await target.repository.find(sourceRef);
        expect(retained, isNotNull);
        expect(retained!.isArchived, isTrue);
        expect(
          retained.credentialTargetIdentity,
          localConfig.credentialTargetIdentity,
        );
        expect(
          (await target.repository.active(
            sourceRef.space,
            sourceRef.modality,
          ))!.id,
          mappedRef.id,
        );

        await target.transfer.restoreApiKeys(
          space: sourceRef.space,
          keys: const TransferApiKeys(),
          mode: TransferConflictMode.replaceCategory,
          configResult: result,
        );

        expect(
          await target.credentials.readFor(
            CloudEngineSnapshot.fromConfig(retained),
          ),
          'local-key',
        );
        final mapped = await target.repository.find(mappedRef);
        expect(mapped, isNotNull);
        expect(
          await target.credentials.readFor(
            CloudEngineSnapshot.fromConfig(mapped!),
          ),
          isNull,
        );
      } finally {
        await target.db.close();
      }
    },
  );

  test('encrypted credential follows remapped incoming id', () async {
    final sourceConfig = _llmConfig(baseUrl: 'https://new.example.com');
    final snapshot = await _exportAiSnapshot(
      config: sourceConfig,
      sourceCredential: 'incoming-key',
    );
    final target = await _createLiveAiTarget();
    addTearDown(target.db.close);
    try {
      final localConfig = await target.repository.save(
        _llmConfig(baseUrl: 'https://old.example.com'),
      );
      await target.repository.activate(localConfig.ref);
      await _insertChatReference(target.db, localConfig);
      await target.llmKeys.write(
        localConfig.space,
        localConfig.id,
        'local-key',
      );

      final result = await DatabaseSnapshotService(
        database: target.db,
        gateway: _CapturingSnapshotGateway(),
        newId: () => 'remapped',
      ).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});
      final mappedRef = result!.importedRefMap[sourceConfig.ref]!;

      await target.transfer.restoreApiKeys(
        space: sourceConfig.space,
        keys: snapshot.keys,
        mode: TransferConflictMode.replaceCategory,
        configResult: result,
      );

      expect(
        await target.llmKeys.read(sourceConfig.space, mappedRef.id),
        'incoming-key',
      );
      expect(
        await target.llmKeys.read(sourceConfig.space, sourceConfig.id),
        'local-key',
      );
    } finally {
      await target.db.close();
    }
  });

  test('no-key matching import retains local key', () async {
    final sourceConfig = _llmConfig(
      baseUrl: 'https://same.example.com',
      model: 'gpt-new',
    );
    final snapshot = await _exportAiSnapshot(
      config: sourceConfig,
      sourceCredential: 'source-key',
    );
    final target = await _createLiveAiTarget();
    addTearDown(target.db.close);
    try {
      final localConfig = await target.repository.save(
        _llmConfig(baseUrl: 'https://same.example.com'),
      );
      await target.repository.activate(localConfig.ref);
      await _insertChatReference(target.db, localConfig);
      await target.llmKeys.write(
        localConfig.space,
        localConfig.id,
        'local-key',
      );

      final result = await DatabaseSnapshotService(
        database: target.db,
        gateway: _CapturingSnapshotGateway(),
      ).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});
      expect(result!.importedRefMap[sourceConfig.ref], sourceConfig.ref);
      expect(result.retainedRefs, contains(sourceConfig.ref));

      await target.transfer.restoreApiKeys(
        space: sourceConfig.space,
        keys: const TransferApiKeys(),
        mode: TransferConflictMode.replaceCategory,
        configResult: result,
      );

      expect(
        await target.llmKeys.read(sourceConfig.space, sourceConfig.id),
        'local-key',
      );
      final restored = await target.repository.find(sourceConfig.ref);
      expect(restored!.modelName, 'gpt-new');
    } finally {
      await target.db.close();
    }
  });

  test(
    'failed key restore cannot send stale key to a changed endpoint',
    () async {
      final sourceConfig = _llmConfig(baseUrl: 'https://new.example.com');
      final snapshot = await _exportAiSnapshot(
        config: sourceConfig,
        sourceCredential: 'incoming-key',
      );
      final target = await _createLiveAiTarget();
      try {
        final localConfig = await target.repository.save(
          _llmConfig(baseUrl: 'https://old.example.com'),
        );
        await target.repository.activate(localConfig.ref);
        await _insertChatReference(target.db, localConfig);
        await target.llmKeys.write(
          localConfig.space,
          localConfig.id,
          'local-key',
        );

        final result = await DatabaseSnapshotService(
          database: target.db,
          gateway: _CapturingSnapshotGateway(),
          newId: () => 'remapped',
        ).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});
        final mappedRef = result!.importedRefMap[sourceConfig.ref]!;
        target.secure.failWrites = true;

        await expectLater(
          target.transfer.restoreApiKeys(
            space: sourceConfig.space,
            keys: snapshot.keys,
            mode: TransferConflictMode.replaceCategory,
            configResult: result,
          ),
          throwsA(isA<LlmProviderKeyStorageException>()),
        );

        expect(
          await target.llmKeys.read(sourceConfig.space, sourceConfig.id),
          'local-key',
        );
        final mapped = await target.repository.find(mappedRef);
        expect(
          await target.credentials.readFor(
            CloudEngineSnapshot.fromConfig(mapped!),
          ),
          isNull,
        );
      } finally {
        await target.db.close();
      }
    },
  );
  test('legacy snapshot restores voice and active state', () async {
    final sourceConfig = _llmConfig(baseUrl: 'https://same.example.com');
    final exported = await _exportAiSnapshot(
      config: sourceConfig,
      sourceCredential: 'source-key',
      legacyVoiceCredential: 'legacy-voice',
      legacyFishCredential: 'legacy-fish',
    );
    final bytes = await _asLegacyAiSnapshot(exported.bytes);
    final target = await _createLiveAiTarget();
    try {
      final result = await DatabaseSnapshotService(
        database: target.db,
        gateway: _CapturingSnapshotGateway(),
      ).importPartialSnapshot(bytes, {SnapshotSection.aiServices});
      expect(result, isNotNull);
      expect(
        await target.repository.active(SpaceId.guest(), AiModality.asr),
        isNotNull,
      );
      expect(
        (await target.repository.active(SpaceId.guest(), AiModality.asr))!.id,
        CloudBuiltInConfigs.mimoAsrId,
      );
      expect(
        await target.repository.active(SpaceId.guest(), AiModality.tts),
        isNull,
      );
      expect(
        await target.repository.find(
          CloudConfigRef(
            space: SpaceId.guest(),
            modality: AiModality.tts,
            id: CloudBuiltInConfigs.fishTtsId,
          ),
        ),
        isNotNull,
      );

      await target.transfer.restoreApiKeys(
        space: SpaceId.guest(),
        keys: TransferApiKeys(
          llmProfiles: exported.keys.llmProfiles,
          voiceApiKey: exported.keys.voiceApiKey,
          fishApiKey: exported.keys.fishApiKey,
        ),
        mode: TransferConflictMode.replaceCategory,
        configResult: result,
      );

      final asr = await target.repository.find(
        CloudConfigRef(
          space: SpaceId.guest(),
          modality: AiModality.asr,
          id: CloudBuiltInConfigs.mimoAsrId,
        ),
      );
      final fish = await target.repository.find(
        CloudConfigRef(
          space: SpaceId.guest(),
          modality: AiModality.tts,
          id: CloudBuiltInConfigs.fishTtsId,
        ),
      );
      expect(
        await target.credentials.readFor(CloudEngineSnapshot.fromConfig(asr!)),
        'legacy-voice',
      );
      expect(
        await target.credentials.readFor(CloudEngineSnapshot.fromConfig(fish!)),
        'legacy-fish',
      );
      await target.repository.ensureBuiltIns(SpaceId.guest());
      final fishAsr = await target.repository.find(
        CloudBuiltInConfigs.fishAsr(SpaceId.guest()).ref,
      );
      expect(
        await target.credentials.readFor(
          CloudEngineSnapshot.fromConfig(fishAsr!),
        ),
        isNull,
      );
    } finally {
      await target.db.close();
    }
  });
  test('voice credential follows remapped active id', () async {
    final sourceConfig = _ttsConfig(baseUrl: 'https://new-voice.example.com');
    final snapshot = await _exportAiSnapshot(
      config: sourceConfig,
      sourceCredential: 'incoming-voice-key',
    );
    final target = await _createLiveAiTarget();
    try {
      final localConfig = await target.repository.save(
        _ttsConfig(baseUrl: 'https://old-voice.example.com'),
      );
      await target.repository.activate(localConfig.ref);
      await _insertTtsChatReference(target.db, localConfig);
      await target.credentials.write(localConfig, 'local-voice-key');

      final result = await DatabaseSnapshotService(
        database: target.db,
        gateway: _CapturingSnapshotGateway(),
        newId: () => 'remapped-tts',
      ).importPartialSnapshot(snapshot.bytes, {SnapshotSection.aiServices});
      final mappedRef = result!.importedRefMap[sourceConfig.ref]!;
      expect(mappedRef.id, isNot(sourceConfig.id));
      expect(
        (await target.repository.active(SpaceId.guest(), AiModality.tts))!.id,
        mappedRef.id,
      );

      await target.transfer.restoreApiKeys(
        space: sourceConfig.space,
        keys: snapshot.keys,
        mode: TransferConflictMode.replaceCategory,
        configResult: result,
      );

      expect(
        await target.credentials.readFor(
          CloudEngineSnapshot.fromConfig(
            (await target.repository.find(sourceConfig.ref))!,
          ),
        ),
        'local-voice-key',
      );
      expect(
        await target.credentials.readFor(
          CloudEngineSnapshot.fromConfig(
            (await target.repository.find(mappedRef))!,
          ),
        ),
        'incoming-voice-key',
      );
    } finally {
      await target.db.close();
    }
  });
}
