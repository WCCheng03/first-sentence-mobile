import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/llm_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_service_config.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

LlmProfileInput input({
  String name = 'OpenAI',
  String baseUrl = 'https://api.openai.com/v1',
  String endpointPath = 'chat/completions',
  String modelId = 'model-id',
  bool isReady = true,
}) {
  return LlmProfileInput(
    displayName: name,
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: baseUrl,
    endpointPath: endpointPath,
    modelId: modelId,
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
    isReady: isReady,
  );
}

void main() {
  late app_db.AppDatabase db;
  late LlmProviderRepository repo;
  late MemorySecureValueStore secure;
  late LlmProviderKeyStore keys;
  late LlmSettingsController controller;

  setUp(() {
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    repo = LlmProviderRepository(db, now: () => DateTime.utc(2026, 12, 9));
    secure = MemorySecureValueStore();
    keys = LlmProviderKeyStore(secure);
    controller = LlmSettingsController(
      repository: repo,
      keyStore: keys,
      space: SpaceId.guest(),
    );
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  test('loads profiles and active id per space', () async {
    final profile = await repo.createProfile(SpaceId.guest(), input());
    await controller.load();
    expect(
      controller.state.profiles.map((item) => item.id),
      contains(profile.id),
    );
    expect(controller.state.activeProfileId, profile.id);
    expect(controller.state.loading, isFalse);
  });

  test('load creates the MiMo card once and does not recreate it', () async {
    await controller.load();
    final created = controller.state.profiles.single;
    expect(created.id, CloudBuiltInConfigs.mimoLlmId);
    expect(created.displayName, 'MiMo');
    expect(created.modelId, mimoDefaultTextModel);
    expect(controller.state.activeProfileId, CloudBuiltInConfigs.mimoLlmId);

    await controller.deleteProfile(CloudBuiltInConfigs.mimoLlmId);
    await controller.load();

    expect(controller.state.profiles, isEmpty);
    expect(controller.state.activeProfileId, isNull);
  });

  test(
    'saves an incomplete draft without activating or requiring a key',
    () async {
      await controller.saveProfile(
        input: input(name: 'Draft', baseUrl: '', endpointPath: '', modelId: ''),
      );

      final draft = (await repo.listProfiles(SpaceId.guest())).single;
      expect(draft.isReady, isFalse);
      expect(controller.state.activeProfileId, isNull);
      expect(await keys.read(SpaceId.guest(), draft.id), isNull);
      expect(controller.state.notice, '草稿已保存');
    },
  );

  test('save and activate writes the key and selects the profile', () async {
    await controller.saveProfile(
      input: input(name: 'New'),
      newApiKey: '  trimmed-secret  ',
      makeActive: true,
    );

    final profile = (await repo.listProfiles(SpaceId.guest())).single;
    expect(profile.isReady, isTrue);
    expect(controller.state.activeProfileId, profile.id);
    expect(await keys.read(SpaceId.guest(), profile.id), 'trimmed-secret');
    expect(controller.state.notice, '配置已保存并启用');
  });

  test('blank key on edit preserves a matching destination secret', () async {
    final profile = await repo.createProfile(SpaceId.guest(), input());
    await keys.write(SpaceId.guest(), profile.id, 'old-secret');

    await controller.saveProfile(
      profileId: profile.id,
      input: input(name: 'One Edit'),
      makeActive: true,
    );

    expect(await keys.read(SpaceId.guest(), profile.id), 'old-secret');
    expect(controller.state.profiles.single.displayName, 'One Edit');
  });

  test(
    'changed destination cannot reuse the old key in a draft activation',
    () async {
      final profile = await repo.createProfile(SpaceId.guest(), input());
      await keys.write(SpaceId.guest(), profile.id, 'old-secret');

      await controller.saveProfile(
        profileId: profile.id,
        input: input(
          name: 'Changed',
          baseUrl: 'https://changed.example.com/v1',
        ),
        makeActive: true,
      );

      expect(controller.state.notice, contains('API Key'));
      expect(await keys.read(SpaceId.guest(), profile.id), 'old-secret');
    },
  );

  test('referenced destination edit returns a new profile id', () async {
    final profile = await repo.createProfile(SpaceId.guest(), input());
    await db
        .into(db.chatSessions)
        .insert(
          app_db.ChatSessionsCompanion.insert(
            id: 'session',
            spaceId: SpaceId.guest().value,
            title: 'Session',
            mode: 'general',
            voiceSnapshotJson: '{}',
            autoPlay: false,
            status: 'active',
            llmConfigId: Value(profile.id),
            createdAt: DateTime.utc(2026, 12, 9),
            updatedAt: DateTime.utc(2026, 12, 9),
          ),
        );

    await controller.saveProfile(
      profileId: profile.id,
      input: input(name: 'Changed', baseUrl: 'https://changed.example.com/v1'),
      newApiKey: 'new-secret',
      makeActive: true,
    );

    final profiles = await repo.listProfiles(SpaceId.guest());
    expect(profiles.map((item) => item.id), contains(profile.id));
    expect(controller.state.activeProfileId, isNot(profile.id));
    expect(
      await keys.read(SpaceId.guest(), controller.state.activeProfileId!),
      'new-secret',
    );
  });

  test('clear key keeps the profile and current state', () async {
    final profile = await repo.createProfile(SpaceId.guest(), input());
    await keys.write(SpaceId.guest(), profile.id, 'secret');

    await controller.clearProfileApiKey(profile.id);

    expect(await keys.read(SpaceId.guest(), profile.id), isNull);
    expect(await repo.findProfile(SpaceId.guest(), profile.id), isNotNull);
  });
  test(
    'draft destination change clears the old key before later reuse',
    () async {
      final profile = await repo.createProfile(SpaceId.guest(), input());
      await keys.write(SpaceId.guest(), profile.id, 'old-secret');

      await controller.saveProfile(
        profileId: profile.id,
        input: input(
          name: 'Draft moved',
          baseUrl: 'https://moved.example.com/v1',
        ),
      );

      expect(await keys.read(SpaceId.guest(), profile.id), isNull);

      await controller.saveProfile(
        profileId: profile.id,
        input: input(
          name: 'Draft moved',
          baseUrl: 'https://moved.example.com/v1',
        ),
        makeActive: true,
      );

      expect(controller.state.notice, contains('API Key'));
    },
  );
}
