import 'package:flutter_test/flutter_test.dart';
import 'package:first_sentence_mobile/features/local_ai/data/llm_provider_key_store.dart';
import 'package:first_sentence_mobile/features/local_ai/domain/space_id.dart';

import '../../../support/local_ai_fakes.dart';

final class _FailAfterOneWriteStore extends MemorySecureValueStore {
  bool _armed = false;
  int _writesSinceArmed = 0;

  void arm() {
    _armed = true;
    _writesSinceArmed = 0;
  }

  @override
  Future<void> write(String key, String value) async {
    if (_armed) {
      _writesSinceArmed++;
      if (_writesSinceArmed == 2) {
        _armed = false;
        throw StateError('injected mid-bundle failure');
      }
    }
    await super.write(key, value);
  }
}

void main() {
  test('keys are isolated by space and profile', () async {
    final store = LlmProviderKeyStore(MemorySecureValueStore());

    await store.write(SpaceId.guest(), 'p1', 'guest-one');
    await store.write(SpaceId.guest(), 'p2', 'guest-two');
    await store.write(SpaceId.forUser(7), 'p1', 'user-one');

    expect(await store.read(SpaceId.guest(), 'p1'), 'guest-one');
    expect(await store.read(SpaceId.guest(), 'p2'), 'guest-two');
    expect(await store.read(SpaceId.forUser(7), 'p1'), 'user-one');
    expect(await store.hasKey(SpaceId.guest(), 'p1'), isTrue);
    expect(await store.hasKey(SpaceId.guest(), 'missing'), isFalse);
    expect(
      LlmProviderKeyStore.storageKey(SpaceId.guest(), 'p1'),
      'llm_api_key:guest:p1',
    );
  });

  test('keys are trimmed and blank keys are rejected', () async {
    final store = LlmProviderKeyStore(MemorySecureValueStore());

    await store.write(SpaceId.guest(), 'p1', '  secret  ');
    expect(await store.read(SpaceId.guest(), 'p1'), 'secret');
    await expectLater(
      store.write(SpaceId.guest(), 'p1', '   '),
      throwsArgumentError,
    );
  });

  test('delete only affects the requested profile', () async {
    final store = LlmProviderKeyStore(MemorySecureValueStore());
    await store.write(SpaceId.guest(), 'p1', 'one');
    await store.write(SpaceId.guest(), 'p2', 'two');

    await store.delete(SpaceId.guest(), 'p1');

    expect(await store.read(SpaceId.guest(), 'p1'), isNull);
    expect(await store.read(SpaceId.guest(), 'p2'), 'two');
  });

  test('storage failures never include the key', () async {
    final backend = MemorySecureValueStore()
      ..failWrites = true
      ..failureMessage = 'rejected super-secret-value';
    final store = LlmProviderKeyStore(backend);

    await expectLater(
      store.write(SpaceId.guest(), 'p1', 'super-secret-value'),
      throwsA(
        isA<LlmProviderKeyStorageException>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('super-secret-value')),
        ),
      ),
    );
  });

  test('read and delete failures use the same safe exception', () async {
    final readBackend = MemorySecureValueStore()
      ..failReads = true
      ..failureMessage = 'read rejected super-secret-value';
    final readStore = LlmProviderKeyStore(readBackend);
    await expectLater(
      readStore.read(SpaceId.guest(), 'p1'),
      throwsA(
        isA<LlmProviderKeyStorageException>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('super-secret-value')),
        ),
      ),
    );

    final deleteBackend = MemorySecureValueStore()
      ..failDeletes = true
      ..failureMessage = 'delete rejected super-secret-value';
    final deleteStore = LlmProviderKeyStore(deleteBackend);
    await expectLater(
      deleteStore.delete(SpaceId.guest(), 'p1'),
      throwsA(
        isA<LlmProviderKeyStorageException>().having(
          (error) => error.toString(),
          'message',
          isNot(contains('super-secret-value')),
        ),
      ),
    );
  });

  test('writeAll restores earlier keys when a later write fails', () async {
    final backend = _FailAfterOneWriteStore();
    final store = LlmProviderKeyStore(backend);
    await store.write(SpaceId.guest(), 'p1', 'old-one');
    await store.write(SpaceId.guest(), 'p2', 'old-two');
    backend.arm();

    await expectLater(
      store.writeAll(SpaceId.guest(), <String, String>{
        'p1': 'new-one',
        'p2': 'new-two',
      }),
      throwsA(isA<LlmProviderKeyStorageException>()),
    );

    expect(await store.read(SpaceId.guest(), 'p1'), 'old-one');
    expect(await store.read(SpaceId.guest(), 'p2'), 'old-two');
  });
}
