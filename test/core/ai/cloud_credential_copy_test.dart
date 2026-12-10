import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/core/ai/cloud_config_repository.dart';
import 'package:first_sentence_mobile/core/ai/cloud_credential_store.dart';
import 'package:first_sentence_mobile/core/ai/cloud_engine_config.dart';
import 'package:first_sentence_mobile/core/db/app_database.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../support/local_ai_fakes.dart';

void main() {
  late AppDatabase db;
  late CloudConfigRepository repository;
  late MemorySecureValueStore secure;
  late CloudCredentialStore credentials;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    repository = CloudConfigRepository(db);
    secure = MemorySecureValueStore();
    credentials = CloudCredentialStore(
      db,
      secureStore: secure,
      repository: () => repository,
    );
  });

  tearDown(() => db.close());

  test('copies a Fish TTS key into the Fish ASR slot', () async {
    final source = await repository.save(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()),
    );
    final target = await repository.save(
      CloudBuiltInConfigs.fishAsr(SpaceId.guest()),
    );
    await credentials.write(source, 'fish-shared-key');

    await credentials.copyFishTtsCredentialToAsr(
      source: source,
      target: target,
    );

    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(target)),
      'fish-shared-key',
    );
  });

  test('explicit copy overwrites an existing ASR key', () async {
    final source = await repository.save(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()),
    );
    final target = await repository.save(
      CloudBuiltInConfigs.fishAsr(SpaceId.guest()),
    );
    await credentials.write(source, 'new-tts-key');
    await credentials.write(target, 'old-asr-key');

    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(target)),
      'old-asr-key',
    );
    await credentials.copyFishTtsCredentialToAsr(
      source: source,
      target: target,
    );

    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(target)),
      'new-tts-key',
    );
  });

  test('rejects cross-space source and target', () async {
    final source = await repository.save(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()),
    );
    final target = CloudBuiltInConfigs.fishAsr(SpaceId.forUser(7));
    await credentials.write(source, 'fish-key');

    await expectLater(
      credentials.copyFishTtsCredentialToAsr(source: source, target: target),
      throwsArgumentError,
    );
    expect(secure.values.values, isNot(contains('unused-target-value')));
  });

  test('rejects non-Fish-TTS source or non-Fish-ASR target', () async {
    final source = await repository.save(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()),
    );
    final target = await repository.save(
      CloudBuiltInConfigs.fishAsr(SpaceId.guest()),
    );
    await credentials.write(source, 'fish-key');

    await expectLater(
      credentials.copyFishTtsCredentialToAsr(
        source: CloudBuiltInConfigs.mimoTts(SpaceId.guest()),
        target: target,
      ),
      throwsArgumentError,
    );
    await expectLater(
      credentials.copyFishTtsCredentialToAsr(
        source: source,
        target: CloudBuiltInConfigs.mimoAsr(SpaceId.guest()),
      ),
      throwsArgumentError,
    );
  });

  test('missing source leaves the target unchanged', () async {
    final source = await repository.save(
      CloudBuiltInConfigs.fishTts(SpaceId.guest()),
    );
    final target = await repository.save(
      CloudBuiltInConfigs.fishAsr(SpaceId.guest()),
    );
    await credentials.write(target, 'existing-asr-key');

    await expectLater(
      credentials.copyFishTtsCredentialToAsr(source: source, target: target),
      throwsA(isA<CloudCredentialStorageException>()),
    );
    expect(
      await credentials.readFor(CloudEngineSnapshot.fromConfig(target)),
      'existing-asr-key',
    );
  });
}
