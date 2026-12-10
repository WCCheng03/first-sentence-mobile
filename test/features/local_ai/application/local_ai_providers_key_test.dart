import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/core/db/app_database_provider.dart';
import 'package:first_sentence_mobile/features/local_ai/application/local_ai_providers.dart';
import 'package:first_sentence_mobile/features/local_ai/application/voice_key_controller.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  test('voice key controls use the unified cloud credential slot', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final secure = MemorySecureValueStore();
    final repository = CloudConfigRepository(db);
    final credentials = CloudCredentialStore(
      db,
      secureStore: secure,
      repository: () => repository,
    );
    await repository.ensureBuiltIns(SpaceId.guest());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureValueStoreProvider.overrideWithValue(secure),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });

    final fish = CloudBuiltInConfigs.fishTts(SpaceId.guest());
    await credentials.write(fish, 'fish-cloud-key');
    final fishKeys = container.read(
      fishVoiceKeyControllerProvider(SpaceId.guest()).notifier,
    );
    await fishKeys.load();
    expect(fishKeys.state.availability, VoiceKeyAvailability.ready);

    final mimo = CloudBuiltInConfigs.mimoTts(SpaceId.guest());
    final mimoKeys = container.read(
      mimoVoiceKeyControllerProvider(SpaceId.guest()).notifier,
    );
    await mimoKeys.load();
    expect(mimoKeys.state.availability, VoiceKeyAvailability.missing);
    expect(await mimoKeys.save('mimo-cloud-key'), isTrue);
    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(mimo)),
      'mimo-cloud-key',
    );
  });
}
