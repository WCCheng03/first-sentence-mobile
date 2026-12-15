import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_exception.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_registry.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart'
    hide LlmProfile;
import 'package:first_sentence_mobile/features/local_ai/data/llm_protocol_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/fish_asr_model.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/local_ai_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/structured_llm_models.dart';

import '../../support/fakes.dart';
import '../../support/local_ai_fakes.dart';

void main() {
  test('pinned completion reuses snapshot with current key', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final backend = MemorySecureValueStore();
    late CloudConfigRepository repository;
    repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: backend,
      repository: () => repository,
    );
    final a = await repository.save(_llmConfig('a', model: 'model-a'));
    final b = await repository.save(_llmConfig('b', model: 'model-b'));
    await credentials.write(a, 'key-a');
    await repository.activate(a.ref);
    await repository.activate(b.ref);

    final adapter = _RecordingLlmAdapter();
    final registry = CloudEngineRegistry(
      credentials: credentials,
      llmAdapters: {LlmProtocol.openAiChatCompletions: adapter},
    );
    final engine = registry.llm(CloudEngineSnapshot.fromConfig(a));

    expect(
      await engine.completeReply(
        space: SpaceId.guest(),
        messages: const [LlmMessage(LlmRole.user, 'hello')],
      ),
      'reply',
    );
    await credentials.write(a, 'key-rotated');
    await engine.completeReply(
      space: SpaceId.guest(),
      messages: const [LlmMessage(LlmRole.user, 'again')],
    );

    expect(adapter.profiles.map((profile) => profile.modelId), [
      'model-a',
      'model-a',
    ]);
    expect(adapter.keys, ['key-a', 'key-rotated']);
  });

  test('foreground structured call uses one text-json attempt', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final backend = MemorySecureValueStore();
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: backend,
      repository: () => repository,
    );
    final config = await repository.save(_llmConfig('a'));
    await credentials.write(config, 'key-a');
    final adapter = _RecordingLlmAdapter(fallback: '{"title":"ok"}');
    final registry = CloudEngineRegistry(
      credentials: credentials,
      llmAdapters: {LlmProtocol.openAiChatCompletions: adapter},
    );

    final result = await registry
        .llm(CloudEngineSnapshot.fromConfig(config))
        .completeStructured(
          space: SpaceId.guest(),
          messages: const [LlmMessage(LlmRole.user, 'hello')],
          schema: const LlmJsonSchema(
            name: 'review',
            schema: {
              'type': 'object',
              'properties': {
                'title': {'type': 'string'},
              },
            },
          ),
        );

    expect(result.value, {'title': 'ok'});
    expect(adapter.completeCalls, 1);
    expect(adapter.structuredCalls, 0);
    expect(adapter.messages.single.last.content, contains('JSON object'));
  });

  test('foreground failure maps once without provider details', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final backend = MemorySecureValueStore();
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: backend,
      repository: () => repository,
    );
    final config = await repository.save(_llmConfig('a'));
    await credentials.write(config, 'secret-value');
    final adapter = _RecordingLlmAdapter(
      failure: const LlmException(LlmFailureKind.unauthorized, statusCode: 401),
    );
    final registry = CloudEngineRegistry(
      credentials: credentials,
      llmAdapters: {LlmProtocol.openAiChatCompletions: adapter},
    );

    await expectLater(
      registry
          .llm(CloudEngineSnapshot.fromConfig(config))
          .completeReply(
            space: SpaceId.guest(),
            messages: const [LlmMessage(LlmRole.user, 'hello')],
          ),
      throwsA(
        isA<LlmException>()
            .having((error) => error.kind, 'kind', LlmFailureKind.unauthorized)
            .having(
              (error) => error.toString(),
              'safe',
              isNot(contains('secret-value')),
            ),
      ),
    );
    expect(adapter.completeCalls, 1);
  });

  test('custom mimo rejects clone before network', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: MemorySecureValueStore(),
      repository: () => repository,
    );
    final config = CloudProviderConfig(
      ref: CloudConfigRef(
        space: SpaceId.guest(),
        modality: AiModality.tts,
        id: 'custom-mimo',
      ),
      adapterType: CloudAdapterType.mimoTts,
      displayName: 'Custom MiMo',
      endpoint: const CloudEndpoint(
        baseUrl: 'https://custom.example.com/v1',
        path: 'chat/completions',
      ),
      modelName: 'mimo-v2.5-tts',
      auth: const CloudAuthConfig.header(
        headerName: 'Authorization',
        valueTemplate: 'Bearer {{apiKey}}',
      ),
    );
    final adapter = RecordingAdapter((_) async {
      throw StateError('network must not run');
    });
    final registry = CloudEngineRegistry(
      credentials: credentials,
      ttsDio: testDio(adapter),
    );

    await expectLater(
      registry
          .ttsForDraft(
            CloudEngineSnapshot.fromConfig(config),
            suppliedKey: 'draft-key',
          )
          .synthesize(
            voice: VoiceSnapshot.forTest(
              sourceKind: VoiceSourceKind.clone,
              sampleAssetId: 'sample',
              sampleSha256: 'hash',
            ),
            text: 'Hello',
            cloneSampleBase64: 'AQID',
          ),
      throwsA(
        isA<CloudEngineException>().having(
          (error) => error.kind,
          'kind',
          CloudFailureKind.configuration,
        ),
      ),
    );
    expect(adapter.requests, isEmpty);
  });

  test('draft tts uses supplied key without saving it', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final backend = MemorySecureValueStore();
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: backend,
      repository: () => repository,
    );
    final config = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    final adapter = RecordingAdapter(
      (_) async => ResponseBody.fromBytes(
        _validMp3Bytes,
        200,
        headers: {
          Headers.contentTypeHeader: ['audio/mpeg'],
        },
      ),
    );
    final registry = CloudEngineRegistry(
      credentials: credentials,
      ttsDio: testDio(adapter),
    );

    final bytes = await registry
        .ttsForDraft(
          CloudEngineSnapshot.fromConfig(config),
          suppliedKey: 'draft-key',
        )
        .synthesize(
          voice: VoiceSnapshot.fishAudioCompatibility('fish-ref'),
          text: 'Hello.',
        );

    expect(bytes, _validMp3Bytes);
    expect(adapter.lastOptions.headers['Authorization'], 'Bearer draft-key');
    expect(backend.values.values, isNot(contains('draft-key')));
  });

  test('registered ASR adapter handles the request', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: MemorySecureValueStore(),
      repository: () => repository,
    );
    final config = await repository.save(
      CloudBuiltInConfigs.mimoAsr(SpaceId.guest()),
    );
    await credentials.write(config, 'asr-key');
    final adapter = _RecordingAsrAdapter();
    final registry = CloudEngineRegistry(
      credentials: credentials,
      asrAdapters: {CloudAdapterType.mimoAsr: adapter},
    );

    final text = await registry
        .asr(CloudEngineSnapshot.fromConfig(config))
        .transcribe(
          audio: Uint8List.fromList([1, 2, 3]),
          mimeType: 'audio/wav',
          language: 'en',
        );

    expect(text, 'registered ASR reply');
    expect(adapter.keys, ['asr-key']);
    expect(adapter.languages, ['en']);
  });

  test('fish ASR uses selected model and stored credential', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: MemorySecureValueStore(),
      repository: () => repository,
    );
    final config = await repository.save(
      CloudBuiltInConfigs.fishAsr(
        SpaceId.guest(),
        model: FishAsrModel.transcribe1Pro,
      ),
    );
    await credentials.write(config, 'fish-asr-key');
    final adapter = RecordingAdapter(
      (_) async => jsonBody({'text': 'hello'}, 200),
    );
    final registry = CloudEngineRegistry(
      credentials: credentials,
      asrDio: testDio(adapter),
    );

    final text = await registry
        .asr(CloudEngineSnapshot.fromConfig(config))
        .transcribe(
          audio: Uint8List.fromList([1, 2, 3]),
          mimeType: 'audio/wav',
          language: 'en',
        );

    expect(text, 'hello');
    expect(adapter.lastOptions.headers['Authorization'], 'Bearer fish-asr-key');
    expect(adapter.lastOptions.headers['model'], 'transcribe-1-pro');
  });

  test('unknown fish model fails before network', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: MemorySecureValueStore(),
      repository: () => repository,
    );
    final config = await repository.save(
      CloudBuiltInConfigs.fishAsr(SpaceId.guest())
          .copyWith(modelName: 'transcribe-1'),
    );
    await credentials.write(config, 'fish-asr-key');
    final adapter = RecordingAdapter((_) async {
      throw StateError('network must not run');
    });
    final registry = CloudEngineRegistry(
      credentials: credentials,
      asrDio: testDio(adapter),
    );

    await expectLater(
      registry
          .asr(CloudEngineSnapshot.fromConfig(config))
          .transcribe(audio: Uint8List.fromList([1]), mimeType: 'audio/wav'),
      throwsA(
        isA<CloudEngineException>().having(
          (error) => error.kind,
          'kind',
          CloudFailureKind.configuration,
        ),
      ),
    );
    expect(adapter.requests, isEmpty);
  });

  test('registered TTS adapter handles the request', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: MemorySecureValueStore(),
      repository: () => repository,
    );
    final config = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    final adapter = _RecordingTtsAdapter();
    final registry = CloudEngineRegistry(
      credentials: credentials,
      ttsAdapters: {CloudAdapterType.fishTts: adapter},
    );

    final bytes = await registry
        .ttsForDraft(
          CloudEngineSnapshot.fromConfig(config),
          suppliedKey: 'tts-key',
        )
        .synthesize(
          voice: VoiceSnapshot.fishAudioCompatibility('fish-ref'),
          text: 'Hello.',
        );

    expect(bytes, [7, 8, 9]);
    expect(adapter.keys, ['tts-key']);
    expect(adapter.texts, ['Hello.']);
  });

  test(
    'Responses snapshot uses the Responses adapter and maps its protocol',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = CloudConfigRepository(db);
      final config = await repository.save(
        CloudProviderConfig(
          ref: CloudConfigRef(
            space: SpaceId.guest(),
            modality: AiModality.llm,
            id: 'llm-resp',
          ),
          adapterType: CloudAdapterType.openAiResponses,
          displayName: 'Responses',
          endpoint: const CloudEndpoint(
            baseUrl: 'https://llm.example.com/v1',
            path: 'responses',
          ),
          modelName: 'gpt-resp',
          auth: const CloudAuthConfig.header(
            headerName: 'Authorization',
            valueTemplate: 'Bearer {{apiKey}}',
          ),
        ),
      );
      final credentials = CloudCredentialStore(
        db,
        secureStore: MemorySecureValueStore(),
        repository: () => repository,
      );
      await credentials.write(config, 'resp-key');
      final adapter = _RecordingLlmAdapter(fallback: 'responses-reply');
      final registry = CloudEngineRegistry(
        credentials: credentials,
        llmAdapters: {LlmProtocol.openAiResponses: adapter},
      );
      final engine = registry.llm(CloudEngineSnapshot.fromConfig(config));
      expect(
        await engine.completeReply(
          space: SpaceId.guest(),
          messages: const [LlmMessage(LlmRole.user, 'hi')],
        ),
        'responses-reply',
      );
      expect(adapter.profiles.single.protocol, LlmProtocol.openAiResponses);
      expect(adapter.keys, ['resp-key']);
    },
  );
}

CloudProviderConfig _llmConfig(String id, {String model = 'model-a'}) =>
    CloudProviderConfig(
      ref: CloudConfigRef(
        space: SpaceId.guest(),
        modality: AiModality.llm,
        id: 'llm-$id',
      ),
      adapterType: CloudAdapterType.openAiChatCompletions,
      displayName: 'Profile $id',
      endpoint: const CloudEndpoint(
        baseUrl: 'https://llm.example.com/v1',
        path: 'chat/completions',
      ),
      modelName: model,
      auth: const CloudAuthConfig.header(
        headerName: 'Authorization',
        valueTemplate: 'Bearer {{apiKey}}',
      ),
    );

class _RecordingLlmAdapter implements LlmProtocolAdapter {
  _RecordingLlmAdapter({this.fallback = 'reply', this.failure});

  final String fallback;
  final LlmException? failure;
  final List<LlmProfile> profiles = [];
  final List<String?> keys = [];
  final List<List<LlmMessage>> messages = [];
  int completeCalls = 0;
  int structuredCalls = 0;

  @override
  Future<String> complete({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) async {
    completeCalls++;
    profiles.add(profile);
    keys.add(apiKey);
    this.messages.add(messages);
    final failure = this.failure;
    if (failure != null) {
      throw failure;
    }
    return fallback;
  }

  @override
  Stream<String> stream({
    required LlmProfile profile,
    required String? apiKey,
    required List<LlmMessage> messages,
    CancelToken? cancelToken,
  }) => Stream.value(fallback);
}

class _RecordingAsrAdapter implements CloudAsrAdapter {
  final List<String?> keys = [];
  final List<String?> languages = [];

  @override
  Future<String> transcribe({
    required CloudVoiceRequestContext context,
    required Uint8List audio,
    required String mimeType,
    String? language,
    CancelToken? cancelToken,
  }) async {
    keys.add(await context.readKey());
    languages.add(language);
    return 'registered ASR reply';
  }
}

class _RecordingTtsAdapter implements CloudTtsAdapter {
  final List<String?> keys = [];
  final List<String> texts = [];

  @override
  Future<Uint8List> synthesize({
    required CloudVoiceRequestContext context,
    required VoiceSnapshot voice,
    required String text,
    String? cloneSampleBase64,
    CancelToken? cancelToken,
  }) async {
    keys.add(await context.readKey());
    texts.add(text);
    return Uint8List.fromList([7, 8, 9]);
  }
}

final Uint8List _validMp3Frame = Uint8List(417)
  ..setRange(0, 4, [0xff, 0xfb, 0x90, 0x64]);
final Uint8List _validMp3Bytes = Uint8List.fromList([
  0x49,
  0x44,
  0x33,
  0x04,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  0x00,
  ..._validMp3Frame,
]);
