import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_asr_model.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../support/local_ai_fakes.dart';

void main() {
  test('snapshots preserve request parameters without secrets', () {
    final params = <String, Object?>{
      'temperature': 0.3,
      'nested': <String, Object?>{'topP': 0.8},
    };
    final config = CloudProviderConfig(
      ref: CloudConfigRef(
        space: SpaceId.guest(),
        modality: AiModality.llm,
        id: 'profile-a',
      ),
      adapterType: CloudAdapterType.openAiChatCompletions,
      displayName: 'A',
      endpoint: const CloudEndpoint(
        baseUrl: 'https://api.example.com/v1',
        path: 'chat/completions',
      ),
      modelName: 'model-a',
      auth: const CloudAuthConfig.header(
        headerName: 'Authorization',
        valueTemplate: 'Bearer {{apiKey}}',
      ),
      extraParams: params,
    );

    final snapshot = CloudEngineSnapshot.fromConfig(config);
    params['temperature'] = 1;
    (params['nested']! as Map<String, Object?>)['topP'] = 0;

    expect(snapshot.extraParams['temperature'], 0.3);
    expect((snapshot.extraParams['nested']! as Map)['topP'], 0.8);
    final encoded = jsonEncode(snapshot.toJson());
    expect(encoded, isNot(contains('super-secret-key')));
    final restored = CloudEngineSnapshot.fromJson(
      jsonDecode(encoded) as Map<String, Object?>,
    );
    expect(restored.ref, snapshot.ref);
    expect(restored.endpoint, snapshot.endpoint);
    expect(restored.auth, snapshot.auth);
    expect(restored.extraParams, snapshot.extraParams);
  });

  test(
    'voice profiles can be listed, activated, archived, and cleared',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = CloudConfigRepository(
        db,
        credentials: CloudCredentialStore(
          db,
          secureStore: MemorySecureValueStore(),
          repository: () => CloudConfigRepository(db),
        ),
      );
      final config = _voiceConfig();

      final saved = await repository.save(config);
      expect(
        (await repository.list(SpaceId.guest(), AiModality.asr)).single.id,
        saved.id,
      );

      await repository.activate(saved.ref);
      expect(
        (await repository.active(SpaceId.guest(), AiModality.asr))?.id,
        saved.id,
      );

      await repository.archiveOrDelete(saved.ref);
      expect(await repository.find(saved.ref), isNotNull);
      expect(await repository.active(SpaceId.guest(), AiModality.asr), isNull);
      expect(await repository.list(SpaceId.guest(), AiModality.asr), isEmpty);
      expect(
        await repository.list(
          SpaceId.guest(),
          AiModality.asr,
          includeArchived: true,
        ),
        hasLength(1),
      );
    },
  );

  test(
    'OpenAI Responses config round-trips through cloud repository',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = CloudConfigRepository(db);
      final saved = await repository.save(
        CloudProviderConfig(
          ref: CloudConfigRef(
            space: SpaceId.guest(),
            modality: AiModality.llm,
            id: 'llm-responses',
          ),
          adapterType: CloudAdapterType.openAiResponses,
          displayName: 'Responses',
          endpoint: const CloudEndpoint(
            baseUrl: 'https://api.openai.com/v1',
            path: 'responses',
          ),
          modelName: 'gpt-test',
          auth: const CloudAuthConfig.header(
            headerName: 'Authorization',
            valueTemplate: 'Bearer {{apiKey}}',
          ),
          extraParams: const {
            'maxOutputTokens': 4096,
            'extraHeaders': <String, String>{},
            'extraQuery': <String, String>{},
          },
        ),
      );
      expect(saved.adapterType, CloudAdapterType.openAiResponses);
      final loaded = await repository.find(saved.ref);
      expect(loaded?.adapterType, CloudAdapterType.openAiResponses);
      expect(loaded?.endpoint.path, 'responses');
      final row = await db.select(db.llmProfiles).getSingle();
      expect(row.protocol, 'openai_responses');
    },
  );

  test('referenced llm destination edit saves a new profile', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final first = await repository.save(_llmConfig());
    final now = DateTime.utc(2026, 12, 9);
    await db
        .into(db.chatSessions)
        .insert(
          ChatSessionsCompanion.insert(
            id: 'session-a',
            spaceId: SpaceId.guest().value,
            title: 'A',
            mode: 'general',
            voiceSnapshotJson: '{}',
            autoPlay: false,
            status: 'complete',
            createdAt: now,
            updatedAt: now,
            llmConfigId: Value(first.id),
          ),
        );

    final changed = await repository.save(
      first.copyWith(
        endpoint: const CloudEndpoint(
          baseUrl: 'https://changed.example.com/v1',
          path: 'chat/completions',
        ),
      ),
    );

    expect(changed.id, isNot(first.id));
    expect((await repository.find(first.ref))?.endpoint, first.endpoint);
    expect((await repository.find(changed.ref))?.endpoint, changed.endpoint);
  });

  test(
    'repeated built-in repair never duplicates referenced configs',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = CloudConfigRepository(db);
      final now = DateTime.utc(2026, 12, 10);
      final legacy = await repository.save(
        CloudBuiltInConfigs.mimoTts(SpaceId.guest()).copyWith(
          endpoint: const CloudEndpoint(
            baseUrl: 'https://legacy-voice.example.com/v1',
            path: 'audio/speech',
          ),
        ),
      );
      await db
          .into(db.chatSessions)
          .insert(
            ChatSessionsCompanion.insert(
              id: 'session-tts',
              spaceId: SpaceId.guest().value,
              title: 'Session',
              mode: 'general',
              voiceSnapshotJson: '{}',
              autoPlay: false,
              status: 'active',
              ttsConfigId: Value(legacy.id),
              createdAt: now,
              updatedAt: now,
            ),
          );

      await repository.ensureBuiltIns(SpaceId.guest());
      await repository.ensureBuiltIns(SpaceId.guest());

      final mimoProfiles = (await repository.list(
        SpaceId.guest(),
        AiModality.tts,
        includeArchived: true,
      )).where((config) => config.adapterType == CloudAdapterType.mimoTts);
      expect(mimoProfiles, hasLength(1));
      expect(
        (await repository.find(legacy.ref))?.endpoint.normalizedKey,
        legacy.endpoint.normalizedKey,
      );
    },
  );

  test('built-ins expose MiMo and Fish ASR with MiMo active', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final space = SpaceId.guest();

    await repository.ensureBuiltIns(space);

    final configs = await repository.list(space, AiModality.asr);
    expect(
      configs.map((config) => config.adapterType),
      unorderedEquals([CloudAdapterType.mimoAsr, CloudAdapterType.fishAsr]),
    );
    expect(
      (await repository.active(space, AiModality.asr))?.id,
      CloudBuiltInConfigs.mimoAsrId,
    );
  });

  test('repeated built-in repair preserves active Fish model', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final space = SpaceId.guest();
    await repository.save(
      CloudBuiltInConfigs.fishAsr(space, model: FishAsrModel.transcribe1Pro),
    );
    await repository.activate(CloudBuiltInConfigs.fishAsr(space).ref);

    await repository.ensureBuiltIns(space);
    await repository.ensureBuiltIns(space);

    final active = await repository.active(space, AiModality.asr);
    expect(active?.id, CloudBuiltInConfigs.fishAsrId);
    expect(active?.modelName, FishAsrModel.transcribe1Pro.wire);
  });
}

CloudProviderConfig _voiceConfig() => CloudProviderConfig(
  ref: CloudConfigRef(
    space: SpaceId.guest(),
    modality: AiModality.asr,
    id: 'voice-a',
  ),
  adapterType: CloudAdapterType.openAiTranscription,
  displayName: 'Voice A',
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

CloudProviderConfig _llmConfig() => CloudProviderConfig(
  ref: CloudConfigRef(
    space: SpaceId.guest(),
    modality: AiModality.llm,
    id: 'llm-a',
  ),
  adapterType: CloudAdapterType.openAiChatCompletions,
  displayName: 'LLM A',
  endpoint: const CloudEndpoint(
    baseUrl: 'https://llm.example.com/v1',
    path: 'chat/completions',
  ),
  modelName: 'model-a',
  auth: const CloudAuthConfig.header(
    headerName: 'Authorization',
    valueTemplate: 'Bearer {{apiKey}}',
  ),
);
