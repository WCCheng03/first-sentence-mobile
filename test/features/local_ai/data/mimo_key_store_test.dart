import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/mimo_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

void main() {
  test('guest and user keys are isolated', () async {
    final store = MimoKeyStore(MemorySecureValueStore());
    await store.write(SpaceId.guest(), 'guest-key');
    await store.write(SpaceId.forUser(7), 'user-key');
    expect(await store.read(SpaceId.guest()), 'guest-key');
    expect(await store.read(SpaceId.forUser(7)), 'user-key');
    expect(
      MimoKeyStore.storageKey(SpaceId.forUser(7)),
      'mimo_voice_api_key:user:7',
    );
  });

  test('saving a malformed-looking key is allowed', () async {
    final store = MimoKeyStore(MemorySecureValueStore());
    await store.write(SpaceId.guest(), 'short');
    expect(await store.read(SpaceId.guest()), 'short');
  });

  test('keys are trimmed and empty keys are rejected', () async {
    final backend = MemorySecureValueStore();
    final store = MimoKeyStore(backend);

    await store.write(SpaceId.guest(), '  key-123  ');
    expect(await store.read(SpaceId.guest()), 'key-123');
    await expectLater(
      store.write(SpaceId.guest(), '   '),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('storage failures never include the stored key', () async {
    final backend = MemorySecureValueStore()
      ..failWrites = true
      ..failureMessage = 'rejected super-secret-value';
    final store = MimoKeyStore(backend);

    await expectLater(
      store.write(SpaceId.guest(), 'super-secret-value'),
      throwsA(
        isA<MimoKeyStorageException>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('super-secret-value')),
        ),
      ),
    );
  });
}
