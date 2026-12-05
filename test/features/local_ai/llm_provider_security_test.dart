import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart' as app_db;
import 'package:first_sentence_mobile/core/theme.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_connection_tester.dart';
import 'package:first_sentence_mobile/features/local_ai/application/llm_settings_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/anthropic_messages_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_client.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/openai_chat_completions_adapter.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_ai/presentation/llm_provider_settings_screen.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_cipher.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_service.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';

import '../../support/fakes.dart';
import '../../support/local_ai_fakes.dart';

/// Unique values, so a leak of one of them can never be a coincidence of the
/// generic copy used elsewhere in the suite.
const _textSecret = 'text-secret-7f3a9c41';
const _voiceSecret = 'voice-secret-2b81d4e6';
const _unauthorizedBody = 'invalid api key $_textSecret';

final class _FailOnceForKeyStore extends MemorySecureValueStore {
  String? failKeyFragment;

  @override
  Future<void> write(String key, String value) async {
    final fragment = failKeyFragment;
    if (fragment != null && key.contains(fragment)) {
      failKeyFragment = null;
      throw StateError('injected storage failure');
    }
    await super.write(key, value);
  }
}

final class _FastConfigTransferCipher extends ConfigTransferCipher {
  @override
  int get iterations => 1000;
}

const _messages = [
  LlmMessage(LlmRole.system, 'Be concise.'),
  LlmMessage(LlmRole.user, 'Hello'),
];

void main() {
  final space = SpaceId.guest();

  test('AI HTTP clients never follow redirects with credentials', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(llmDioProvider).options.followRedirects, isFalse);
    expect(container.read(mimoDioProvider).options.followRedirects, isFalse);
  });

  group('text key secrecy', () {
    late app_db.AppDatabase db;
    late LlmProviderRepository repo;
    late LlmProviderKeyStore keyStore;
    late MemorySecureValueStore secure;
    late RecordingAdapter wire;
    late DefaultLlmClient client;

    setUp(() {
      db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      secure = MemorySecureValueStore();
      repo = LlmProviderRepository(
        db,
        now: () => DateTime.utc(2026, 10, 24, 12),
      );
      keyStore = LlmProviderKeyStore(secure);

      final dio = Dio();
      wire = RecordingAdapter(
        (_) async => jsonBody({
          'error': {'message': _unauthorizedBody},
        }, 401),
      );
      dio.httpClientAdapter = wire;

      client = DefaultLlmClient(repo, keyStore, {
        LlmProtocol.openAiChatCompletions: OpenAiChatCompletionsAdapter(dio),
        LlmProtocol.anthropicMessages: AnthropicMessagesAdapter(dio),
      });
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'a 401 body echoing the key never reaches the exception text',
      () async {
        final profile = await repo.createProfile(space, _openAiInput());
        await keyStore.write(space, profile.id, _textSecret);

        Object? failure;
        try {
          await client
              .streamReply(space: space, messages: _messages)
              .drain<void>();
        } catch (error) {
          failure = error;
        }

        expect(failure, isA<LlmException>());
        final exception = failure! as LlmException;
        expect(exception.kind, LlmFailureKind.unauthorized);
        expect(exception.statusCode, 401);
        // The provider body really did echo the stored key.
        expect(_unauthorizedBody, contains(_textSecret));
        expect(
          secure.values[LlmProviderKeyStore.storageKey(space, profile.id)],
          _textSecret,
        );
        // Neither the safe message nor the whole exception text may repeat it.
        expect(exception.safeMessage, isNot(contains(_textSecret)));
        expect(exception.toString(), isNot(contains(_textSecret)));
        expect(wire.requests, hasLength(1));
      },
    );

    test('the key never appears in the drift profile rows', () async {
      final profile = await repo.createProfile(space, _openAiInput());
      await keyStore.write(space, profile.id, _textSecret);

      final profileRows = await db.select(db.llmProfiles).get();
      expect(profileRows.map((row) => row.id), [profile.id]);
      expect(
        jsonEncode([for (final row in profileRows) row.toJson()]),
        isNot(contains(_textSecret)),
      );

      final activeRows = await db.select(db.llmActiveProfiles).get();
      expect(
        jsonEncode([for (final row in activeRows) row.toJson()]),
        isNot(contains(_textSecret)),
      );
    });
  });

  group('active profile deletion', () {
    late app_db.AppDatabase db;
    late LlmProviderRepository repo;
    late LlmProviderKeyStore keyStore;
    late MimoKeyStore voiceKeyStore;
    late RecordingAdapter wire;
    late DefaultLlmClient client;

    setUp(() {
      db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      repo = LlmProviderRepository(
        db,
        now: () => DateTime.utc(2026, 10, 24, 12),
      );
      keyStore = LlmProviderKeyStore(MemorySecureValueStore());
      voiceKeyStore = MimoKeyStore(MemorySecureValueStore());

      // A wire that answers successfully, behind the real adapters. A client-side
      // fallback to the remaining profile would then produce a reply instead of a
      // throw and would reach the wire; both are asserted below.
      wire = RecordingAdapter(
        (options) async => options.responseType == ResponseType.stream
            ? _openAiStreamBody()
            : _openAiCompleteBody(),
      );
      final dio = Dio()..httpClientAdapter = wire;
      client = DefaultLlmClient(repo, keyStore, {
        LlmProtocol.openAiChatCompletions: OpenAiChatCompletionsAdapter(dio),
        LlmProtocol.anthropicMessages: AnthropicMessagesAdapter(dio),
      });
    });

    tearDown(() async {
      await db.close();
    });

    test(
      'deleting the active profile blocks text without a fallback',
      () async {
        final active = await repo.createProfile(space, _openAiInput());
        // A second profile exists, so a silent fallback would be observable.
        await repo.createProfile(space, _openAiInput(name: 'Second profile'));
        await keyStore.write(space, active.id, _textSecret);

        await repo.deleteProfile(space, active.id);

        expect(await repo.activeProfile(space), isNull);
        await expectLater(
          client.streamReply(space: space, messages: _messages).drain<void>(),
          throwsA(
            isA<LlmException>().having(
              (error) => error.kind,
              'kind',
              LlmFailureKind.configuration,
            ),
          ),
        );
        await expectLater(
          client.completeReply(space: space, messages: _messages),
          throwsA(
            isA<LlmException>().having(
              (error) => error.kind,
              'kind',
              LlmFailureKind.configuration,
            ),
          ),
        );

        // No request reached the wire: `_resolveRequest` blocked both calls before
        // any adapter ran, so no other profile was substituted for the deleted one.
        expect(wire.requests, isEmpty);
      },
    );

    test('deleting the text profile keeps the mimo voice key', () async {
      final active = await repo.createProfile(space, _openAiInput());
      await keyStore.write(space, active.id, _textSecret);
      await voiceKeyStore.write(space, _voiceSecret);

      await repo.deleteProfile(space, active.id);

      expect(await voiceKeyStore.read(space), _voiceSecret);
      expect(await repo.activeProfile(space), isNull);
    });
  });

  group('connection test', () {
    late app_db.AppDatabase db;
    late LlmProviderRepository repo;
    late LlmProviderKeyStore keyStore;
    late MimoKeyStore voiceKeyStore;
    late _FailOnceForKeyStore secure;
    late RecordingAdapter wire;

    setUp(() {
      db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      secure = _FailOnceForKeyStore();
      repo = LlmProviderRepository(
        db,
        now: () => DateTime.utc(2026, 10, 24, 12),
      );
      keyStore = LlmProviderKeyStore(secure);
      voiceKeyStore = MimoKeyStore(secure);
      wire = RecordingAdapter(
        (_) async => jsonBody({
          'choices': [
            {
              'message': {'content': 'OK'},
            },
          ],
        }, 200),
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('persists neither the draft profile nor its key', () async {
      final dio = Dio()..httpClientAdapter = wire;
      final controller = LlmSettingsController(
        repository: repo,
        keyStore: keyStore,
        voiceKeyStore: voiceKeyStore,
        connectionTester: LlmConnectionTester({
          LlmProtocol.openAiChatCompletions: OpenAiChatCompletionsAdapter(dio),
          LlmProtocol.anthropicMessages: AnthropicMessagesAdapter(dio),
        }),
        space: space,
      );
      addTearDown(controller.dispose);
      await controller.load();

      await controller.testConnection(
        input: _openAiInput(name: 'Draft only'),
        apiKey: _textSecret,
      );

      expect(controller.state.connectionResult?.ok, isTrue);
      expect(wire.requests, hasLength(1));
      expect(wire.lastOptions.headers['Authorization'], 'Bearer $_textSecret');
      // Nothing was stored: no profile row, no active pointer, no secure key.
      expect(await repo.listProfiles(space), isEmpty);
      expect(await repo.activeProfile(space), isNull);
      expect(
        secure.values.keys.where((key) => key.startsWith('llm_api_key:')),
        isEmpty,
      );
      expect(await keyStore.read(space, 'connection-test'), isNull);
      // The notice stays fixed copy and never echoes the key.
      expect(controller.state.notice, '连接测试成功');
      expect(controller.state.notice, isNot(contains(_textSecret)));
    });
  });

  group('AI transfer key bundle', () {
    late app_db.AppDatabase db;
    late LlmProviderRepository repo;
    late LlmProviderKeyStore keyStore;
    late MimoKeyStore voiceKeyStore;
    late FishTtsKeyStore fishKeyStore;
    late _FailOnceForKeyStore secure;
    late AiSettingsTransferStore transfer;

    setUp(() {
      db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      secure = _FailOnceForKeyStore();
      repo = LlmProviderRepository(
        db,
        now: () => DateTime.utc(2026, 10, 24, 12),
      );
      keyStore = LlmProviderKeyStore(secure);
      voiceKeyStore = MimoKeyStore(secure);
      fishKeyStore = FishTtsKeyStore(secure);
      transfer = AiSettingsTransferStore(
        profiles: repo,
        llmKeys: keyStore,
        voiceKeys: voiceKeyStore,
        fishKeys: fishKeyStore,
      );
    });

    tearDown(() async {
      await db.close();
    });

    test('readApiKeys bundles existing text, voice, and Fish keys', () async {
      final first = await repo.createProfile(space, _openAiInput());
      final second = await repo.createProfile(
        space,
        _openAiInput(name: 'Second transfer profile'),
      );
      await keyStore.write(space, first.id, _textSecret);
      await voiceKeyStore.write(space, _voiceSecret);
      await fishKeyStore.write(space, 'fish-transfer-secret');

      final keys = await transfer.readApiKeys(space);

      expect(keys.llmProfiles, {first.id: _textSecret});
      expect(keys.voiceApiKey, _voiceSecret);
      expect(keys.fishApiKey, 'fish-transfer-secret');
      expect(keys.llmProfiles, isNot(contains(second.id)));

      final settings = await transfer.snapshotAiSettings(space);
      final snapshotText = jsonEncode(settings.toJson());
      expect(snapshotText, isNot(contains(_textSecret)));
      expect(snapshotText, isNot(contains(_voiceSecret)));
      expect(snapshotText, isNot(contains('fish-transfer-secret')));
    });

    test('older bundled keys without Fish remain readable', () {
      final keys = TransferApiKeys.fromJson(const <String, Object?>{
        'llmProfiles': <String, String>{'legacy-profile': 'legacy-text'},
        'voiceApiKey': 'legacy-voice',
      });

      expect(keys.llmProfiles, {'legacy-profile': 'legacy-text'});
      expect(keys.voiceApiKey, 'legacy-voice');
      expect(keys.fishApiKey, isNull);
    });

    test(
      'encrypted transfer round-trips Fish without plaintext exposure',
      () async {
        final profile = await repo.createProfile(
          space,
          _openAiInput(name: 'Fish transfer profile'),
        );
        await keyStore.write(space, profile.id, _textSecret);
        await voiceKeyStore.write(space, _voiceSecret);
        await fishKeyStore.write(space, 'fish-transfer-secret');
        final service = ConfigTransferService(
          aiSettings: transfer,
          cipher: _FastConfigTransferCipher(),
        );

        final envelopeJson = await service.encryptApiKeysForSnapshot(
          space,
          password: 'fish transfer password',
        );

        expect(envelopeJson, isNot(contains('fish-transfer-secret')));
        expect(envelopeJson, isNot(contains(_voiceSecret)));
        expect(envelopeJson, isNot(contains(_textSecret)));

        secure.values.clear();
        final keys = await service.decryptApiKeysFromSnapshot(
          envelopeJson,
          password: 'fish transfer password',
        );
        expect(keys.fishApiKey, 'fish-transfer-secret');

        await service.restoreApiKeysForSnapshot(
          space,
          keys: keys,
          mode: TransferConflictMode.replaceCategory,
        );

        expect(await keyStore.read(space, profile.id), _textSecret);
        expect(await voiceKeyStore.read(space), _voiceSecret);
        expect(await fishKeyStore.read(space), 'fish-transfer-secret');
      },
    );

    test(
      'mergeKeepLocal imports new keys but preserves conflicting keys',
      () async {
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local conflict'),
          id: 'conflict',
        );
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local only'),
          id: 'local-only',
        );
        await keyStore.write(space, 'conflict', 'local-conflict-key');
        await keyStore.write(space, 'local-only', 'local-only-key');
        await voiceKeyStore.write(space, 'local-voice-key');
        await fishKeyStore.write(space, 'local-fish-key');

        await transfer.restoreAiSettings(
          space: space,
          settings: TransferAiSettings(
            profiles: [
              _transferProfileMap(id: 'conflict', name: 'Imported conflict'),
              _transferProfileMap(id: 'imported-only', name: 'Imported only'),
            ],
            activeProfileId: 'conflict',
          ),
          mode: TransferConflictMode.mergeKeepLocal,
        );
        await transfer.restoreApiKeys(
          space: space,
          keys: const TransferApiKeys(
            llmProfiles: {
              'conflict': 'imported-conflict-key',
              'imported-only': 'imported-only-key',
            },
            voiceApiKey: 'imported-voice-key',
          ),
          mode: TransferConflictMode.mergeKeepLocal,
        );

        expect(await keyStore.read(space, 'conflict'), 'local-conflict-key');
        expect(await keyStore.read(space, 'local-only'), 'local-only-key');
        expect(
          await keyStore.read(space, 'imported-only'),
          'imported-only-key',
        );
        expect(await voiceKeyStore.read(space), 'local-voice-key');
        expect(await fishKeyStore.read(space), 'local-fish-key');
      },
    );

    test(
      'mergeKeepLocal fills a missing key for a conflicting profile',
      () async {
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local conflict without key'),
          id: 'conflict',
        );

        await transfer.restoreAiSettings(
          space: space,
          settings: TransferAiSettings(
            profiles: [
              _transferProfileMap(id: 'conflict', name: 'Imported conflict'),
            ],
            activeProfileId: 'conflict',
          ),
          mode: TransferConflictMode.mergeKeepLocal,
        );
        await transfer.restoreApiKeys(
          space: space,
          keys: const TransferApiKeys(
            llmProfiles: {'conflict': 'imported-conflict-key'},
            fishApiKey: 'imported-fish-key',
          ),
          mode: TransferConflictMode.mergeKeepLocal,
        );

        expect(await keyStore.read(space, 'conflict'), 'imported-conflict-key');
        expect(await fishKeyStore.read(space), 'imported-fish-key');
      },
    );

    test('mergeUseImport replaces conflicting keys and clears absent imported keys', () async {
      await repo.createProfile(
        space,
        _openAiInput(name: 'Local conflict'),
        id: 'conflict',
      );
      await repo.createProfile(
        space,
        _openAiInput(name: 'Local only'),
        id: 'local-only',
      );
      await keyStore.write(space, 'conflict', 'local-conflict-key');
      await keyStore.write(space, 'local-only', 'local-only-key');
      await voiceKeyStore.write(space, 'local-voice-key');
      await fishKeyStore.write(space, 'local-fish-key');

      await transfer.restoreAiSettings(
        space: space,
        settings: TransferAiSettings(
          profiles: [
            _transferProfileMap(id: 'conflict', name: 'Imported conflict'),
          ],
          activeProfileId: 'conflict',
        ),
        mode: TransferConflictMode.mergeUseImport,
      );
      await transfer.restoreApiKeys(
        space: space,
        keys: const TransferApiKeys(
          llmProfiles: {'conflict': 'imported-conflict-key'},
        ),
        mode: TransferConflictMode.mergeUseImport,
      );

      expect(await keyStore.read(space, 'conflict'), 'imported-conflict-key');
      expect(await keyStore.read(space, 'local-only'), 'local-only-key');
      expect(await voiceKeyStore.read(space), isNull);
      expect(await fishKeyStore.read(space), isNull);
    });

    test(
      'replaceCategory clears old profile keys before writing imported keys',
      () async {
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local one'),
          id: 'local-one',
        );
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local two'),
          id: 'local-two',
        );
        await keyStore.write(space, 'local-one', 'local-one-key');
        await keyStore.write(space, 'local-two', 'local-two-key');
        await voiceKeyStore.write(space, 'local-voice-key');
        await fishKeyStore.write(space, 'local-fish-key');

        await transfer.restoreAiSettings(
          space: space,
          settings: TransferAiSettings(
            profiles: [
              _transferProfileMap(id: 'imported-one', name: 'Imported one'),
            ],
            activeProfileId: 'imported-one',
          ),
          mode: TransferConflictMode.replaceCategory,
        );
        await transfer.restoreApiKeys(
          space: space,
          keys: const TransferApiKeys(
            llmProfiles: {'imported-one': 'imported-one-key'},
            voiceApiKey: 'imported-voice-key',
          ),
          mode: TransferConflictMode.replaceCategory,
        );

        expect(await keyStore.read(space, 'local-one'), isNull);
        expect(await keyStore.read(space, 'local-two'), isNull);
        expect(await keyStore.read(space, 'imported-one'), 'imported-one-key');
        expect(await voiceKeyStore.read(space), 'imported-voice-key');
        expect(await fishKeyStore.read(space), isNull);
      },
    );

    test('replaceCategory replaces the local Fish key', () async {
      await repo.createProfile(
        space,
        _openAiInput(name: 'Local profile'),
        id: 'local-profile',
      );
      await fishKeyStore.write(space, 'local-fish-key');

      await transfer.restoreAiSettings(
        space: space,
        settings: TransferAiSettings(
          profiles: [
            _transferProfileMap(id: 'imported-profile', name: 'Imported'),
          ],
          activeProfileId: 'imported-profile',
        ),
        mode: TransferConflictMode.replaceCategory,
      );
      await transfer.restoreApiKeys(
        space: space,
        keys: const TransferApiKeys(fishApiKey: 'imported-fish-key'),
        mode: TransferConflictMode.replaceCategory,
      );

      expect(await fishKeyStore.read(space), 'imported-fish-key');
    });

    test(
      'voice write failure rolls back imported and removed text keys',
      () async {
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local profile'),
          id: 'local-profile',
        );
        await keyStore.write(space, 'local-profile', 'local-profile-key');
        await voiceKeyStore.write(space, 'local-voice-key');

        await transfer.restoreAiSettings(
          space: space,
          settings: TransferAiSettings(
            profiles: [
              _transferProfileMap(id: 'imported-profile', name: 'Imported'),
            ],
            activeProfileId: 'imported-profile',
          ),
          mode: TransferConflictMode.replaceCategory,
        );
        secure.failKeyFragment = 'mimo_voice_api_key';

        Object? failure;
        try {
          await transfer.restoreApiKeys(
            space: space,
            keys: const TransferApiKeys(
              llmProfiles: {'imported-profile': 'imported-key'},
              voiceApiKey: 'imported-voice-key',
            ),
            mode: TransferConflictMode.replaceCategory,
          );
        } catch (error) {
          failure = error;
        }

        expect(failure, isA<MimoKeyStorageException>());
        expect(
          await keyStore.read(space, 'local-profile'),
          'local-profile-key',
        );
        expect(await keyStore.read(space, 'imported-profile'), isNull);
        expect(await voiceKeyStore.read(space), 'local-voice-key');
      },
    );

    test('Fish write failure rolls back text, voice, and Fish keys', () async {
      await repo.createProfile(
        space,
        _openAiInput(name: 'Local profile'),
        id: 'local-profile',
      );
      await keyStore.write(space, 'local-profile', 'local-profile-key');
      await voiceKeyStore.write(space, 'local-voice-key');
      await fishKeyStore.write(space, 'local-fish-key');

      await transfer.restoreAiSettings(
        space: space,
        settings: TransferAiSettings(
          profiles: [
            _transferProfileMap(id: 'imported-profile', name: 'Imported'),
          ],
          activeProfileId: 'imported-profile',
        ),
        mode: TransferConflictMode.replaceCategory,
      );
      secure.failKeyFragment = 'fish_tts_api_key';

      Object? failure;
      try {
        await transfer.restoreApiKeys(
          space: space,
          keys: const TransferApiKeys(
            llmProfiles: {'imported-profile': 'imported-key'},
            voiceApiKey: 'imported-voice',
            fishApiKey: 'imported-fish',
          ),
          mode: TransferConflictMode.replaceCategory,
        );
      } catch (error) {
        failure = error;
      }

      expect(failure, isA<FishTtsKeyStorageException>());
      expect(await keyStore.read(space, 'local-profile'), 'local-profile-key');
      expect(await keyStore.read(space, 'imported-profile'), isNull);
      expect(await voiceKeyStore.read(space), 'local-voice-key');
      expect(await fishKeyStore.read(space), 'local-fish-key');
    });

    test(
      'rejects keys for profiles outside imported settings before writing',
      () async {
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local profile'),
          id: 'local-profile',
        );
        await keyStore.write(space, 'local-profile', 'local-profile-key');

        await transfer.restoreAiSettings(
          space: space,
          settings: TransferAiSettings(
            profiles: [
              _transferProfileMap(
                id: 'imported-profile',
                name: 'Imported profile',
              ),
            ],
            activeProfileId: 'imported-profile',
          ),
          mode: TransferConflictMode.mergeUseImport,
        );

        Object? failure;
        try {
          await transfer.restoreApiKeys(
            space: space,
            keys: const TransferApiKeys(
              llmProfiles: {
                'imported-profile': _textSecret,
                'outside-profile': _voiceSecret,
              },
            ),
            mode: TransferConflictMode.mergeUseImport,
          );
        } catch (error) {
          failure = error;
        }

        expect(failure, isA<ArgumentError>());
        expect(failure.toString(), isNot(contains(_textSecret)));
        expect(failure.toString(), isNot(contains(_voiceSecret)));
        expect(await keyStore.read(space, 'imported-profile'), isNull);
        expect(await keyStore.read(space, 'outside-profile'), isNull);
        expect(
          await keyStore.read(space, 'local-profile'),
          'local-profile-key',
        );
      },
    );
    test(
      'key storage failure is safe and does not roll back profile settings',
      () async {
        await repo.createProfile(
          space,
          _openAiInput(name: 'Local profile'),
          id: 'local-profile',
        );
        secure.failWrites = true;

        await transfer.restoreAiSettings(
          space: space,
          settings: TransferAiSettings(
            profiles: [
              _transferProfileMap(
                id: 'imported-profile',
                name: 'Imported profile',
              ),
            ],
            activeProfileId: 'imported-profile',
          ),
          mode: TransferConflictMode.mergeUseImport,
        );

        expect(
          (await repo.findProfile(space, 'imported-profile'))?.displayName,
          'Imported profile',
        );

        Object? failure;
        try {
          await transfer.restoreApiKeys(
            space: space,
            keys: const TransferApiKeys(
              llmProfiles: {'imported-profile': _textSecret},
            ),
            mode: TransferConflictMode.mergeUseImport,
          );
        } catch (error) {
          failure = error;
        }

        expect(failure, isA<LlmProviderKeyStorageException>());
        expect(failure.toString(), isNot(contains(_textSecret)));
        expect(
          secure.values[LlmProviderKeyStore.storageKey(
            space,
            'imported-profile',
          )],
          isNull,
        );
        expect(
          (await repo.findProfile(space, 'imported-profile'))?.displayName,
          'Imported profile',
        );
      },
    );
  });
  group('settings screen', () {
    late app_db.AppDatabase db;
    late LlmProviderRepository repo;
    late LlmProviderKeyStore keyStore;
    late MemorySecureValueStore secure;
    late ProviderContainer container;

    /// Everything a user could read on screen: rendered text, input decoration
    /// strings (label, hint, helper, error) and the text sitting inside every
    /// editable field. A prefilled key field or a key echoed into a hint must
    /// not be able to hide from this helper.
    String visibleText(WidgetTester tester) {
      final parts = <String>[];
      for (final text in tester.widgetList<Text>(find.byType(Text))) {
        parts.add(text.data ?? text.textSpan?.toPlainText() ?? '');
      }
      for (final decorator in tester.widgetList<InputDecorator>(
        find.byType(InputDecorator),
      )) {
        parts.addAll([
          decorator.decoration.labelText ?? '',
          decorator.decoration.hintText ?? '',
          decorator.decoration.helperText ?? '',
          decorator.decoration.errorText ?? '',
        ]);
      }
      for (final field in tester.widgetList<TextField>(
        find.byType(TextField),
      )) {
        parts.add(field.controller?.text ?? '');
      }
      return parts.join('\n');
    }

    Future<void> pumpSettings(
      WidgetTester tester, {
      required String textSecret,
    }) async {
      // The editor sheet is taller than a phone screen, so the tests run on a
      // tall surface and keep every field hit-testable.
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      db = app_db.AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      secure = MemorySecureValueStore();
      repo = LlmProviderRepository(
        db,
        now: () => DateTime.utc(2026, 10, 24, 12),
      );
      keyStore = LlmProviderKeyStore(secure);
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureValueStoreProvider.overrideWithValue(secure),
        ],
      );
      addTearDown(container.dispose);

      final profile = await repo.createProfile(space, _openAiInput());
      await keyStore.write(space, profile.id, textSecret);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(),
            home: LlmProviderSettingsScreen(
              space: space,
              initialTab: LlmSettingsTab.text,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The page really rendered the stored profile with its key behind it.
      expect(find.text('当前'), findsOneWidget);
      expect(await keyStore.read(space, profile.id), textSecret);
    }

    testWidgets('the stored text key is visible only after explicit reveal', (
      tester,
    ) async {
      await pumpSettings(tester, textSecret: _textSecret);
      expect(visibleText(tester), isNot(contains(_textSecret)));

      // The editor opens with a fixed password-style mask, not the key.
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();

      final keyField = tester.widget<TextField>(
        find.byKey(const Key('llm-api-key')),
      );
      expect(keyField.controller?.text, '••••••••••••');
      expect(keyField.obscureText, isTrue);
      expect(
        tester
            .widget<InputDecorator>(
              find.descendant(
                of: find.byKey(const Key('llm-api-key')),
                matching: find.byType(InputDecorator),
              ),
            )
            .decoration
            .hintText,
        '输入 API Key',
      );
      expect(visibleText(tester), isNot(contains(_textSecret)));

      await tester.tap(find.byTooltip('显示 API Key'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('llm-api-key')))
            .controller
            ?.text,
        _textSecret,
      );
      expect(visibleText(tester), contains(_textSecret));

      await tester.tap(find.byTooltip('隐藏 API Key'));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('llm-api-key')))
            .controller
            ?.text,
        '••••••••••••',
      );
      expect(visibleText(tester), isNot(contains(_textSecret)));
    });
  });
}

ResponseBody _openAiStreamBody() => ResponseBody.fromString(
  'data: {"choices":[{"delta":{"content":"fallback-reply"}}]}\n\n'
  'data: [DONE]\n\n',
  200,
  headers: {
    Headers.contentTypeHeader: ['text/event-stream'],
  },
);

ResponseBody _openAiCompleteBody() => ResponseBody.fromString(
  '{"choices":[{"message":{"content":"fallback-reply"}}]}',
  200,
  headers: {
    Headers.contentTypeHeader: [Headers.jsonContentType],
  },
);

Map<String, Object?> _transferProfileMap({
  required String id,
  required String name,
}) {
  return <String, Object?>{
    'id': id,
    'displayName': name,
    'protocol': LlmProtocol.openAiChatCompletions.wire,
    'baseUrl': 'https://openai.test/v1',
    'endpointPath': 'chat/completions',
    'modelId': 'gpt-test',
    'authHeaderName': 'Authorization',
    'authValueTemplate': 'Bearer {{apiKey}}',
    'anthropicVersion': null,
    'maxOutputTokens': defaultMaxOutputTokens,
    'extraHeaders': <String, String>{},
    'extraQuery': <String, String>{},
  };
}

LlmProfileInput _openAiInput({String name = 'OpenAI endpoint'}) {
  return LlmProfileInput(
    displayName: name,
    protocol: LlmProtocol.openAiChatCompletions,
    baseUrl: 'https://openai.test/v1',
    endpointPath: 'chat/completions',
    modelId: 'gpt-test',
    authHeaderName: 'Authorization',
    authValueTemplate: 'Bearer {{apiKey}}',
  );
}
