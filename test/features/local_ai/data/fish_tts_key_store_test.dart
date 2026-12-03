import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/fish_tts_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  test('Fish and MiMo keys use separate storage by space', () async {
    final backend = MemorySecureValueStore();
    final fishStore = FishTtsKeyStore(backend);
    final mimoStore = MimoKeyStore(backend);

    await fishStore.write(SpaceId.guest(), ' guest-fish ');
    await mimoStore.write(SpaceId.guest(), 'guest-mimo');
    await fishStore.write(SpaceId.forUser(7), 'user-fish');

    expect(
      FishTtsKeyStore.storageKey(SpaceId.guest()),
      'fish_tts_api_key:guest',
    );
    expect(
      FishTtsKeyStore.storageKey(SpaceId.forUser(7)),
      'fish_tts_api_key:user:7',
    );
    expect(
      MimoKeyStore.storageKey(SpaceId.guest()),
      'mimo_voice_api_key:guest',
    );
    expect(await fishStore.read(SpaceId.guest()), 'guest-fish');
    expect(await mimoStore.read(SpaceId.guest()), 'guest-mimo');
    expect(await fishStore.read(SpaceId.forUser(7)), 'user-fish');
  });

  test(
    'hasKey masks the value, trims writes, and clear is idempotent',
    () async {
      final store = FishTtsKeyStore(MemorySecureValueStore());

      expect(await store.hasKey(SpaceId.guest()), isFalse);
      await store.write(SpaceId.guest(), '  fish-secret  ');
      expect(await store.hasKey(SpaceId.guest()), isTrue);
      expect(await store.read(SpaceId.guest()), 'fish-secret');

      await store.clear(SpaceId.guest());
      await store.clear(SpaceId.guest());

      expect(await store.hasKey(SpaceId.guest()), isFalse);
      expect(await store.read(SpaceId.guest()), isNull);
    },
  );

  test('blank keys are rejected without writing', () async {
    final backend = MemorySecureValueStore();
    final store = FishTtsKeyStore(backend);

    await expectLater(store.write(SpaceId.guest(), '   '), throwsArgumentError);

    expect(backend.values, isEmpty);
  });

  test('storage failures use a safe exception that omits the key', () async {
    final backend = MemorySecureValueStore()
      ..failWrites = true
      ..failureMessage = 'rejected super-secret-value';
    final store = FishTtsKeyStore(backend);

    await expectLater(
      store.write(SpaceId.guest(), 'super-secret-value'),
      throwsA(
        isA<FishTtsKeyStorageException>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('super-secret-value')),
        ),
      ),
    );
  });
}
