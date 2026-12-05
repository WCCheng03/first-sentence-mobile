import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/fish_tts_key_store.dart';
import '../data/fish_tts_settings_repository.dart';
import '../data/fish_voice_repository.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';

const Object _unset = Object();

class FishTtsSettingsState {
  const FishTtsSettingsState({
    this.loading = true,
    this.busy = false,
    this.model = FishTtsModel.s3Pro,
    this.keyConfigured = false,
    this.fishSessionCount = 0,
    this.fishVoiceCount = 0,
    this.errorMessage,
  });

  final bool loading;
  final bool busy;
  final FishTtsModel model;
  final bool keyConfigured;
  final int fishSessionCount;
  final int fishVoiceCount;
  final String? errorMessage;

  FishTtsSettingsState copyWith({
    bool? loading,
    bool? busy,
    FishTtsModel? model,
    bool? keyConfigured,
    int? fishSessionCount,
    int? fishVoiceCount,
    Object? errorMessage = _unset,
  }) {
    return FishTtsSettingsState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      model: model ?? this.model,
      keyConfigured: keyConfigured ?? this.keyConfigured,
      fishSessionCount: fishSessionCount ?? this.fishSessionCount,
      fishVoiceCount: fishVoiceCount ?? this.fishVoiceCount,
      errorMessage: identical(errorMessage, _unset)
          ? this.errorMessage
          : errorMessage as String?,
    );
  }
}

/// Loads and mutates the per-space Fish settings without retaining the key.
class FishTtsSettingsController extends StateNotifier<FishTtsSettingsState> {
  FishTtsSettingsController({
    required this._repository,
    required this._keyStore,
    required this._voices,
    required this._space,
  }) : super(const FishTtsSettingsState());

  static const String _loadFailedMessage = '读取 Fish 设置失败，请稍后重试';
  static const String _saveFailedMessage = '保存 Fish 设置失败，请稍后重试';
  static const String _emptyKeyMessage = '请输入 Fish Audio API Key';
  static const String _keySaveFailedMessage = 'Fish Audio API Key 保存失败，请稍后重试';
  static const String _keyClearFailedMessage = 'Fish Audio API Key 清除失败，请稍后重试';

  final FishTtsSettingsRepository _repository;
  final FishTtsKeyStore _keyStore;
  final FishVoiceRepository _voices;
  final SpaceId _space;

  bool _operationInFlight = false;
  bool _disposed = false;

  Future<void> load() async {
    if (_operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: true, busy: false, errorMessage: null);
    try {
      final snapshot = await _readSnapshot();
      if (_disposed) {
        return;
      }
      state = snapshot.copyWith(loading: false);
    } catch (_) {
      _setError(_loadFailedMessage, loading: false);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<void> saveConfig({required FishTtsModel model}) async {
    if (_operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, errorMessage: null);
    try {
      await _repository.save(_space, FishTtsSettings(model: model));
      final snapshot = await _readSnapshot();
      if (_disposed) {
        return;
      }
      state = snapshot.copyWith(loading: false, busy: false);
    } catch (_) {
      _setError(_saveFailedMessage);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<void> saveKey(String key) async {
    if (_operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, errorMessage: null);
    try {
      await _keyStore.write(_space, key);
      if (_disposed) {
        return;
      }
      state = state.copyWith(loading: false, busy: false, keyConfigured: true);
    } on ArgumentError {
      _setError(_emptyKeyMessage);
    } on FishTtsKeyStorageException {
      _setError(_keySaveFailedMessage);
    } catch (_) {
      _setError(_keySaveFailedMessage);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<void> clearKey() async {
    if (_operationInFlight) {
      return;
    }
    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, errorMessage: null);
    try {
      await _keyStore.clear(_space);
      if (_disposed) {
        return;
      }
      state = state.copyWith(loading: false, busy: false, keyConfigured: false);
    } on FishTtsKeyStorageException {
      _setError(_keyClearFailedMessage);
    } catch (_) {
      _setError(_keyClearFailedMessage);
    } finally {
      _operationInFlight = false;
    }
  }

  Future<FishTtsSettingsState> _readSnapshot() async {
    final settings = await _repository.read(_space);
    final keyConfigured = await _keyStore.hasKey(_space);
    final fishSessionCount = await _repository.fishSessionCount(_space);
    final fishVoiceCount = (await _voices.listVoices(_space)).length;
    return FishTtsSettingsState(
      loading: false,
      model: settings?.model ?? FishTtsModel.s3Pro,
      keyConfigured: keyConfigured,
      fishSessionCount: fishSessionCount,
      fishVoiceCount: fishVoiceCount,
    );
  }

  void _setError(String message, {bool loading = false}) {
    if (_disposed) {
      return;
    }
    state = state.copyWith(
      loading: loading,
      busy: false,
      errorMessage: message,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
