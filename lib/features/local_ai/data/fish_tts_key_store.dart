import '../domain/space_id.dart';
import 'mimo_key_store.dart';

class FishTtsKeyStorageException implements Exception {
  const FishTtsKeyStorageException();

  @override
  String toString() => 'Fish API Key 安全存储操作失败';
}

/// Stores the Fish Audio credential separately from MiMo voice keys.
class FishTtsKeyStore {
  FishTtsKeyStore(this._store);

  final SecureValueStore _store;

  static String storageKey(SpaceId space) => 'fish_tts_api_key:${space.value}';

  Future<String?> read(SpaceId space) async {
    try {
      return await _store.read(storageKey(space));
    } catch (_) {
      throw const FishTtsKeyStorageException();
    }
  }

  /// Reports whether a non-empty Fish key exists without returning it.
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
      throw const FishTtsKeyStorageException();
    }
  }

  Future<void> clear(SpaceId space) async {
    try {
      await _store.delete(storageKey(space));
    } catch (_) {
      throw const FishTtsKeyStorageException();
    }
  }
}
