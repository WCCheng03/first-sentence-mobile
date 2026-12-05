import 'dart:io';
import 'dart:typed_data';

import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/core/db/database_snapshot_providers.dart';
import 'package:first_sentence_mobile/core/io/device_file_gateway.dart';
import 'package:first_sentence_mobile/core/io/snapshot_file_gateway.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_repository.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/llm_provider_models.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';
import 'package:first_sentence_mobile/features/local_learning/application/config_transfer_providers.dart';
import 'package:first_sentence_mobile/features/local_learning/domain/config_transfer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
