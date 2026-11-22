import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/features/local_ai/application/llm_connection_tester.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

LlmProfileInput input({
  String name = 'OpenAI',
  LlmProtocol protocol = LlmProtocol.openAiChatCompletions,
  String baseUrl = 'https://api.openai.com/v1',
  String endpointPath = 'chat/completions',
  String modelId = 'model-id',
  String? authHeaderName = 'Authorization',
  String? authValueTemplate = 'Bearer {{apiKey}}',
  int maxOutputTokens = defaultMaxOutputTokens,
  Map<String, String> extraHeaders = const {},
  Map<String, String> extraQuery = const {},
}) {
  return LlmProfileInput(
    displayName: name,
    protocol: protocol,
    baseUrl: baseUrl,
    endpointPath: endpointPath,
    modelId: modelId,
    authHeaderName: authHeaderName,
    authValueTemplate: authValueTemplate,
    maxOutputTokens: maxOutputTokens,
    extraHeaders: extraHeaders,
    extraQuery: extraQuery,
  );
}

void main() {
  late app_db.AppDatabase db;
  late LlmProviderRepository repo;
  late MemorySecureValueStore backend;
  late LlmProviderKeyStore keys;
  late MimoKeyStore voiceKeys;
  late SettingsProtocolAdapter adapter;
  late LlmSettingsController controller;

  LlmSettingsController buildController({
    SecureValueStore? store,
    SpaceId? space,
  }) {
    final secureStore = store ?? backend;
    return LlmSettingsController(
      repository: repo,
      keyStore: LlmProviderKeyStore(secureStore),
      voiceKeyStore: MimoKeyStore(secureStore),
      connectionTester: LlmConnectionTester({
        LlmProtocol.openAiChatCompletions: adapter,
      }),
      space: space ?? SpaceId.guest(),
    );
  }

  setUp(() {
    db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
    repo = LlmProviderRepository(db, now: () => DateTime.utc(2026, 10, 24, 12));
    backend = MemorySecureValueStore();
    keys = LlmProviderKeyStore(backend);
    voiceKeys = MimoKeyStore(backend);
    adapter = SettingsProtocolAdapter();
    controller = buildController();
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  test('loads profiles active id and voice status per space', () async {
    final profile = await repo.createProfile(
      SpaceId.guest(),
      input(name: 'OpenAI'),
    );
    await voiceKeys.write(SpaceId.guest(), 'voice-secret');
    await controller.load();
    expect(controller.state.profiles.single.id, profile.id);
    expect(controller.state.activeProfileId, profile.id);
    expect(controller.state.voiceConfigured, isTrue);
    expect(controller.state.loading, isFalse);
    expect(controller.state.notice, isNull);
  });

  test('blank key on edit preserves the existing secret', () async {
    final profile = await repo.createProfile(
      SpaceId.guest(),
      input(name: 'One'),
    );
    await keys.write(SpaceId.guest(), profile.id, 'old-secret');
    await controller.saveProfile(
      profileId: profile.id,
      input: input(name: 'One Edit'),
    );
    expect(await keys.read(SpaceId.guest(), profile.id), 'old-secret');
    expect(controller.state.profiles.single.displayName, 'One Edit');
    expect(controller.state.notice, isNot(contains('old-secret')));
  });

  test('select and delete update active without fallback', () async {
    final first = await repo.createProfile(SpaceId.guest(), input(name: 'One'));
    final second = await repo.createProfile(
      SpaceId.guest(),
      input(name: 'Two'),
    );
    await controller.selectProfile(second.id);
    expect(controller.state.activeProfileId, second.id);
    await keys.write(SpaceId.guest(), second.id, 'second-secret');
    await controller.deleteProfile(second.id);
    expect(controller.state.activeProfileId, isNull);
    expect(controller.state.profiles.map((p) => p.id), [first.id]);
    expect(await keys.read(SpaceId.guest(), second.id), isNull);
  });

  test('connection test does not persist draft or key', () async {
    final countBefore = (await repo.listProfiles(SpaceId.guest())).length;
    await controller.testConnection(
      input: input(name: 'Draft'),
      apiKey: 'secret',
    );
    expect((await repo.listProfiles(SpaceId.guest())).length, countBefore);
    expect(await keys.read(SpaceId.guest(), 'draft-id'), isNull);
    expect(controller.state.connectionResult?.ok, isTrue);
    expect(adapter.lastApiKey, 'secret');
  });

  test('voice key save does not change active text profile', () async {
    final profile = await repo.createProfile(
      SpaceId.guest(),
      input(name: 'One'),
    );
    await controller.saveVoiceKey('voice-only');
    expect(controller.state.activeProfileId, profile.id);
    expect(await voiceKeys.read(SpaceId.guest()), 'voice-only');
    expect(controller.state.voiceConfigured, isTrue);
  });

  test('profiles stay isolated per space', () async {
    await repo.createProfile(SpaceId.guest(), input(name: 'Guest'));
    await repo.createProfile(SpaceId.forUser(7), input(name: 'User'));
    final userController = buildController(space: SpaceId.forUser(7));
    addTearDown(userController.dispose);

    await userController.load();
    await controller.load();

    expect(userController.state.profiles.single.displayName, 'User');
    expect(userController.state.activeProfileId, isNotNull);
    expect(controller.state.profiles.single.displayName, 'Guest');
  });

  test(
    'saveProfile stores a trimmed key and activates a new profile',
    () async {
      await controller.saveProfile(
        input: input(name: 'New'),
        newApiKey: '  trimmed-secret \n',
      );

      final profiles = await repo.listProfiles(SpaceId.guest());
      expect(profiles, hasLength(1));
      expect(controller.state.activeProfileId, profiles.single.id);
      expect(
        await keys.read(SpaceId.guest(), profiles.single.id),
        'trimmed-secret',
      );
      expect(controller.state.notice, isNot(contains('trimmed-secret')));
    },
  );

  test(
    'makeActive switches the active profile and never reads a key',
    () async {
      final first = await repo.createProfile(
        SpaceId.guest(),
        input(name: 'One'),
      );
      final second = await repo.createProfile(
        SpaceId.guest(),
        input(name: 'Two'),
      );

      await controller.saveProfile(
        profileId: second.id,
        input: input(name: 'Two Edit'),
        makeActive: true,
      );

      expect(controller.state.activeProfileId, second.id);
      // The update must not drop or duplicate any row. Repository order is
      // creation time then id, and the fake clock is frozen, so the ids are
      // unordered here.
      expect(controller.state.profiles.map((p) => p.id).toSet(), {
        first.id,
        second.id,
      });
      expect(await keys.read(SpaceId.guest(), second.id), isNull);
    },
  );

  test('clearProfileApiKey removes one key and keeps every profile', () async {
    final first = await repo.createProfile(SpaceId.guest(), input(name: 'One'));
    final second = await repo.createProfile(
      SpaceId.guest(),
      input(name: 'Two'),
    );
    await keys.write(SpaceId.guest(), first.id, 'first-secret');
    await keys.write(SpaceId.guest(), second.id, 'second-secret');

    await controller.clearProfileApiKey(first.id);

    expect(await keys.read(SpaceId.guest(), first.id), isNull);
    expect(await keys.read(SpaceId.guest(), second.id), 'second-secret');
    expect(controller.state.profiles, hasLength(2));
    expect(controller.state.activeProfileId, first.id);
    expect(controller.state.notice, isNot(contains('first-secret')));
  });

  test(
    'blank api key on a test reuses the stored key for the test only',
    () async {
      final profile = await repo.createProfile(
        SpaceId.guest(),
        input(name: 'One'),
      );
      await keys.write(SpaceId.guest(), profile.id, 'stored-secret');
      final storedBefore = Map<String, String>.of(backend.values);

      await controller.testConnection(
        input: profile.toInput(),
        profileId: profile.id,
      );

      expect(adapter.completeCalls, 1);
      expect(adapter.lastApiKey, 'stored-secret');
      expect(controller.state.connectionResult?.ok, isTrue);
      expect(controller.state.testingConnection, isFalse);
      expect(backend.values, storedBefore);
      expect(controller.state.notice, isNot(contains('stored-secret')));
    },
  );

  test('failed connection tests expose only the safe message', () async {
    adapter.completeError = const LlmException(
      LlmFailureKind.unauthorized,
      statusCode: 401,
      safeMessage: 'API Key 无效或无权限',
    );

    await controller.testConnection(
      input: input(name: 'Draft'),
      apiKey: 'secret',
    );

    expect(controller.state.connectionResult?.ok, isFalse);
    expect(
      controller.state.connectionResult?.failureKind,
      LlmFailureKind.unauthorized,
    );
    expect(controller.state.testingConnection, isFalse);
    expect(controller.state.notice, isNot(contains('secret')));
  });

  test('invalid profile input reports a fixed notice', () async {
    await controller.saveProfile(input: input(name: '   '));

    expect(controller.state.profiles, isEmpty);
    expect(controller.state.activeProfileId, isNull);
    expect(controller.state.busy, isFalse);
    expect(controller.state.notice, '配置信息无效，请检查输入');
  });

  test('key write failure keeps the profile and hides the key', () async {
    backend.failWrites = true;

    await controller.saveProfile(
      input: input(name: 'One'),
      newApiKey: 'super-secret-key',
    );

    expect(controller.state.profiles, hasLength(1));
    expect(controller.state.activeProfileId, isNotNull);
    expect(controller.state.busy, isFalse);
    expect(controller.state.notice, isNot(contains('super-secret-key')));
  });

  test(
    'delete keeps the profile when the secure key cannot be deleted',
    () async {
      final profile = await repo.createProfile(
        SpaceId.guest(),
        input(name: 'One'),
      );
      await keys.write(SpaceId.guest(), profile.id, 'keep-secret');
      backend.failDeletes = true;

      await controller.deleteProfile(profile.id);

      expect(await repo.findProfile(SpaceId.guest(), profile.id), isNotNull);
      expect(controller.state.profiles.map((p) => p.id), [profile.id]);
      expect(controller.state.activeProfileId, profile.id);
      expect(controller.state.busy, isFalse);
      expect(await keys.read(SpaceId.guest(), profile.id), 'keep-secret');
      expect(controller.state.notice, isNot(contains('keep-secret')));
    },
  );

  test('a failed key delete does not block later operations', () async {
    final profile = await repo.createProfile(
      SpaceId.guest(),
      input(name: 'One'),
    );
    await keys.write(SpaceId.guest(), profile.id, 'keep-secret');
    backend.failDeletes = true;
    await controller.deleteProfile(profile.id);
    expect(controller.state.profiles, hasLength(1));

    backend.failDeletes = false;
    await controller.clearProfileApiKey(profile.id);

    expect(await keys.read(SpaceId.guest(), profile.id), isNull);
    expect(controller.state.notice, 'API Key 已清除');
  });
  test('load failure reports a fixed notice', () async {
    backend.failReads = true;

    await controller.load();

    expect(controller.state.loading, isFalse);
    expect(controller.state.notice, '读取失败，请稍后重试');
  });

  test('voice key failures report a fixed notice without the key', () async {
    backend.failWrites = true;

    await controller.saveVoiceKey('voice-secret');

    expect(controller.state.voiceConfigured, isFalse);
    expect(controller.state.busy, isFalse);
    expect(controller.state.notice, isNot(contains('voice-secret')));
  });

  test('clearVoiceKey clears only the voice key', () async {
    final profile = await repo.createProfile(
      SpaceId.guest(),
      input(name: 'One'),
    );
    await voiceKeys.write(SpaceId.guest(), 'voice-secret');

    await controller.clearVoiceKey();

    expect(await voiceKeys.read(SpaceId.guest()), isNull);
    expect(controller.state.voiceConfigured, isFalse);
    expect(controller.state.activeProfileId, profile.id);
    expect(controller.state.profiles, hasLength(1));
  });

  test('concurrent saves are ignored while one save runs', () async {
    final store = GatedSecureValueStore(MemorySecureValueStore());
    final gated = buildController(store: store);
    addTearDown(gated.dispose);
    final gate = Completer<void>();
    store.gate = gate;

    final first = gated.saveProfile(
      input: input(name: 'One'),
      newApiKey: 'secret-one',
    );
    expect(gated.state.busy, isTrue);
    final second = gated.saveProfile(
      input: input(name: 'Two'),
      newApiKey: 'secret-two',
    );
    gate.complete();
    await first;
    await second;

    final profiles = await repo.listProfiles(SpaceId.guest());
    expect(profiles.map((p) => p.displayName), ['One']);
    expect(store.writes, hasLength(1));
    expect(gated.state.busy, isFalse);
  });

  test('connection tests are ignored while one test runs', () async {
    final gate = Completer<void>();
    adapter.gate = gate;

    final first = controller.testConnection(
      input: input(name: 'One'),
      apiKey: 'secret-one',
    );
    expect(controller.state.testingConnection, isTrue);
    expect(controller.state.busy, isFalse);
    final second = controller.testConnection(
      input: input(name: 'Two'),
      apiKey: 'secret-two',
    );
    gate.complete();
    await first;
    await second;

    expect(adapter.completeCalls, 1);
    expect(adapter.lastApiKey, 'secret-one');
    expect(controller.state.testingConnection, isFalse);
    expect(controller.state.connectionResult?.ok, isTrue);
  });
}

class SettingsProtocolAdapter implements LlmProtocolAdapter {
  Object? completeError;
  Completer<void>? gate;
  int streamCalls = 0;
  int completeCalls = 0;
  LlmProfile? lastProfile;
  String? lastApiKey;
  List<LlmMessage>? lastMessages;

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) {
    streamCalls++;
    return const Stream<String>.empty();
  }

  @override
  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    completeCalls++;
    lastProfile = profile;
    lastApiKey = apiKey;
    lastMessages = messages;
    final pending = gate;
    if (pending != null) {
      await pending.future;
    }
    final error = completeError;
    if (error != null) {
      throw error;
    }
    return 'OK';
  }
}

class GatedSecureValueStore implements SecureValueStore {
  GatedSecureValueStore(this._delegate);

  final SecureValueStore _delegate;
  final List<String> writes = <String>[];
  Completer<void>? gate;

  @override
  Future<String?> read(String key) => _delegate.read(key);

  @override
  Future<void> write(String key, String value) async {
    writes.add(key);
    final pending = gate;
    if (pending != null) {
      await pending.future;
    }
    await _delegate.write(key, value);
  }

  @override
  Future<void> delete(String key) => _delegate.delete(key);
}
