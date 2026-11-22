import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../domain/space_id.dart';

abstract interface class SecureValueStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

class FlutterSecureValueStore implements SecureValueStore {
  FlutterSecureValueStore([FlutterSecureStorage? storage])
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MimoKeyStorageException implements Exception {
  const MimoKeyStorageException();

  @override
  String toString() => 'MiMo API Key 安全存储操作失败';
}

/// Voice-only MiMo credential store.
///
/// The key owns its own namespace since the legacy migration split the single
/// MiMo key into a text profile key and this voice key. Text model
/// configuration never reads it; voice settings only read it when the user
/// explicitly reveals it or a voice operation needs the credential.
class MimoKeyStore {
  MimoKeyStore(this._store);

  final SecureValueStore _store;

  static String storageKey(SpaceId space) =>
      'mimo_voice_api_key:${space.value}';

  Future<String?> read(SpaceId space) async {
    try {
      return await _store.read(storageKey(space));
    } catch (_) {
      throw const MimoKeyStorageException();
    }
  }

  /// Reports whether a non-empty voice key exists without returning it.
  Future<bool> hasKey(SpaceId space) async {
    final value = await read(space);
    return value != null && value.trim().isNotEmpty;
  }

  Future<void> write(SpaceId space, String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('api key must not be empty');
    }

    try {
      await _store.write(storageKey(space), trimmed);
    } catch (_) {
      throw const MimoKeyStorageException();
    }
  }

  Future<void> clear(SpaceId space) async {
    try {
      await _store.delete(storageKey(space));
    } catch (_) {
      throw const MimoKeyStorageException();
    }
  }
}
