import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/llm_provider_key_store.dart';
import '../data/llm_provider_repository.dart';
import '../data/mimo_key_store.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import 'llm_connection_tester.dart';

const Object _unset = Object();

/// Fixed, key-free copy. A notice must never echo a key, a request body or a
/// provider response, so every failure path reuses one of these strings.
const String _loadFailedNotice = '读取失败，请稍后重试';
const String _saveFailedNotice = '保存失败，请稍后重试';
const String _invalidProfileNotice = '配置信息无效，请检查输入';
const String _keyWriteFailedNotice = 'API Key 保存失败，配置已保存但不含 Key';
const String _keyDeleteFailedNotice = 'API Key 删除失败，配置已保留';
const String _keyClearFailedNotice = 'API Key 清除失败，请稍后重试';
const String _keyReadFailedNotice = 'API Key 读取失败，无法测试连接';
const String _voiceKeyWriteFailedNotice = '语音 API Key 保存失败，请稍后重试';
const String _voiceKeyClearFailedNotice = '语音 API Key 清除失败，请稍后重试';
const String _emptyVoiceKeyNotice = '请输入 MiMo API Key';
const String _profileMissingNotice = '配置不存在，无法操作';

/// Snapshot of everything the settings page renders for one space.
class LlmSettingsState {
  const LlmSettingsState({
    this.loading = true,
    this.busy = false,
    this.testingConnection = false,
    this.profiles = const [],
    this.activeProfileId,
    this.notice,
    this.connectionResult,
    this.voiceConfigured = false,
  });

  final bool loading;
  final bool busy;
  final bool testingConnection;

  /// Stored profiles in repository order. They never contain an API key.
  final List<LlmProfile> profiles;

  /// Null means "no active profile"; the UI must then block text AI instead of
  /// falling back to another profile.
  final String? activeProfileId;

  /// Fixed, key-free status message.
  final String? notice;

  /// Outcome of the last connection test. Never carries a key or a body.
  final LlmConnectionTestResult? connectionResult;

  /// True when the MiMo voice key is stored; unrelated to the text profiles.
  final bool voiceConfigured;

  LlmSettingsState copyWith({
    bool? loading,
    bool? busy,
    bool? testingConnection,
    List<LlmProfile>? profiles,
    Object? activeProfileId = _unset,
    Object? notice = _unset,
    Object? connectionResult = _unset,
    bool? voiceConfigured,
  }) {
    return LlmSettingsState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      testingConnection: testingConnection ?? this.testingConnection,
      profiles: profiles ?? this.profiles,
      activeProfileId: identical(activeProfileId, _unset)
          ? this.activeProfileId
          : activeProfileId as String?,
      notice: identical(notice, _unset) ? this.notice : notice as String?,
      connectionResult: identical(connectionResult, _unset)
          ? this.connectionResult
          : connectionResult as LlmConnectionTestResult?,
      voiceConfigured: voiceConfigured ?? this.voiceConfigured,
    );
  }
}

class _Snapshot {
  const _Snapshot({
    required this.profiles,
    required this.activeProfileId,
    required this.voiceConfigured,
  });

  final List<LlmProfile> profiles;
  final String? activeProfileId;
  final bool voiceConfigured;
}

/// Drives the settings page: text provider profiles, their per-profile secure
/// keys and the separate MiMo voice key.
///
/// Every state-writing async operation is guarded against re-entry, and a
/// failed operation reports fixed copy that never contains a key.
class LlmSettingsController extends StateNotifier<LlmSettingsState> {
  LlmSettingsController({
    required this._repository,
    required this._keyStore,
    required this._voiceKeyStore,
    required this._connectionTester,
    required this._space,
    this.onDataChanged,
  }) : super(const LlmSettingsState());

  final LlmProviderRepository _repository;
  final LlmProviderKeyStore _keyStore;
  final MimoKeyStore _voiceKeyStore;
  final LlmConnectionTester _connectionTester;
  final SpaceId _space;
  final void Function()? onDataChanged;
  bool _dataChanged = false;

  void _markDataChanged() => _dataChanged = true;

  void _flushDataChange() {
    if (_dataChanged) {
      _dataChanged = false;
      onDataChanged?.call();
    }
  }

  /// Re-entry guard. It is deliberately separate from the visible [busy] and
  /// [testingConnection] flags: those describe the operation to the UI, while
  /// this one keeps a second call from interleaving with a running operation.
  bool _operationInFlight = false;

  Future<void> load() async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: true, notice: null);
    try {
      final snapshot = await _readSnapshot(requireVoiceStatus: true);
      if (!mounted) {
        return;
      }
      state = _stateFrom(snapshot, loading: false, notice: null);
    } catch (_) {
      _failFast(_loadFailedNotice);
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  /// Creates or updates a profile.
  ///
  /// A blank [newApiKey] keeps the stored key of an existing profile: the key
  /// is neither read nor echoed. Clearing a key is only possible through
  /// [clearProfileApiKey].
  Future<void> saveProfile({
    String? profileId,
    required LlmProfileInput input,
    String? newApiKey,
    bool makeActive = false,
  }) async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, notice: null);
    final trimmedKey = newApiKey?.trim();
    final existingId = profileId?.trim();
    try {
      final profile = existingId == null || existingId.isEmpty
          ? await _repository.createProfile(_space, input)
          : await _repository.updateProfile(_space, existingId, input);
      _markDataChanged();
      if (trimmedKey != null && trimmedKey.isNotEmpty) {
        await _keyStore.write(_space, profile.id, trimmedKey);
        _markDataChanged();
      }
      if (makeActive) {
        await _repository.setActiveProfile(_space, profile.id);
        _markDataChanged();
      }
      final snapshot = await _readSnapshot();
      if (!mounted) {
        return;
      }
      state = _stateFrom(snapshot, loading: false, notice: '配置已保存');
    } on ArgumentError {
      await _fail(_invalidProfileNotice);
    } on LlmProviderKeyStorageException {
      // The profile row is already stored; only the key is missing, and the
      // profile stays usable for providers that need no key at all.
      await _fail(_keyWriteFailedNotice);
    } catch (_) {
      await _fail(_saveFailedNotice);
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  Future<void> selectProfile(String id) async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, notice: null);
    try {
      await _repository.setActiveProfile(_space, id);
      _markDataChanged();
      final snapshot = await _readSnapshot();
      if (!mounted) {
        return;
      }
      state = _stateFrom(snapshot, loading: false, notice: '已切换当前配置');
    } on ArgumentError {
      await _fail(_profileMissingNotice);
    } catch (_) {
      await _fail(_saveFailedNotice);
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  /// Deletes the secure key first and only then the profile row. A key
  /// deletion failure keeps the profile, so a stored key is never orphaned by
  /// a profile the user can still select.
  Future<void> deleteProfile(String id) async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, notice: null);
    try {
      final keyDeleted = await _deleteSecureKey(id);
      if (!keyDeleted) {
        // The profile stays: a stored key must never outlive its row.
        await _fail(_keyDeleteFailedNotice);
        return;
      }
      await _repository.deleteProfile(_space, id);
      _markDataChanged();
      final snapshot = await _readSnapshot();
      if (!mounted) {
        return;
      }
      state = _stateFrom(snapshot, loading: false, notice: '配置已删除');
    } on ArgumentError {
      await _fail(_profileMissingNotice);
    } catch (_) {
      await _fail(_saveFailedNotice);
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  Future<void> clearProfileApiKey(String id) async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, notice: null);
    try {
      await _keyStore.delete(_space, id);
      _markDataChanged();
      final snapshot = await _readSnapshot();
      if (!mounted) {
        return;
      }
      state = _stateFrom(snapshot, loading: false, notice: 'API Key 已清除');
    } on LlmProviderKeyStorageException {
      await _fail(_keyClearFailedNotice);
    } catch (_) {
      await _fail(_keyClearFailedNotice);
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  /// Tests a draft without saving it.
  ///
  /// A blank [apiKey] together with a [profileId] reads that profile's stored
  /// key for this single request only; it is never persisted, logged or put
  /// into the state.
  Future<void> testConnection({
    required LlmProfileInput input,
    String? apiKey,
    String? profileId,
  }) async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(
      loading: false,
      testingConnection: true,
      notice: null,
      connectionResult: null,
    );
    var resolvedKey = apiKey?.trim();
    final existingId = profileId?.trim();
    try {
      if ((resolvedKey == null || resolvedKey.isEmpty) &&
          existingId != null &&
          existingId.isNotEmpty) {
        resolvedKey = await _keyStore.read(_space, existingId);
      }
      final result = await _connectionTester.test(
        input: input,
        apiKey: resolvedKey,
      );
      if (!mounted) {
        return;
      }
      state = state.copyWith(
        loading: false,
        testingConnection: false,
        connectionResult: result,
        notice: result.ok ? '连接测试成功' : null,
      );
    } on LlmProviderKeyStorageException {
      if (!mounted) {
        return;
      }
      state = state.copyWith(
        testingConnection: false,
        notice: _keyReadFailedNotice,
      );
    } catch (_) {
      if (!mounted) {
        return;
      }
      state = state.copyWith(
        testingConnection: false,
        // The catch-all result reuses the shared mapper so an unexpected
        // failure still reads as a parsing problem and never as a generic
        // sentence.
        connectionResult: LlmConnectionTestResult(
          ok: false,
          failureKind: LlmFailureKind.invalidResponse,
          safeMessage: llmSafeMessageForKind(LlmFailureKind.invalidResponse),
        ),
      );
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  /// Stores the MiMo voice key. It never touches the text profiles or the
  /// active text profile.
  Future<void> saveVoiceKey(String key) async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, notice: null);
    try {
      await _voiceKeyStore.write(_space, key);
      _markDataChanged();
      final snapshot = await _readSnapshot();
      if (!mounted) {
        return;
      }
      state = _stateFrom(snapshot, loading: false, notice: '语音 API Key 已保存');
    } on ArgumentError {
      await _fail(_emptyVoiceKeyNotice);
    } on MimoKeyStorageException {
      await _fail(_voiceKeyWriteFailedNotice);
    } catch (_) {
      await _fail(_voiceKeyWriteFailedNotice);
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  Future<void> clearVoiceKey() async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, notice: null);
    try {
      await _voiceKeyStore.clear(_space);
      _markDataChanged();
      final snapshot = await _readSnapshot();
      if (!mounted) {
        return;
      }
      state = _stateFrom(snapshot, loading: false, notice: '语音 API Key 已清除');
    } on MimoKeyStorageException {
      await _fail(_voiceKeyClearFailedNotice);
    } catch (_) {
      await _fail(_voiceKeyClearFailedNotice);
    } finally {
      _flushDataChange();
      _operationInFlight = false;
    }
  }

  /// Returns false when the secure key could not be deleted; the caller then
  /// keeps the profile row.
  Future<bool> _deleteSecureKey(String id) async {
    try {
      await _keyStore.delete(_space, id);
      _markDataChanged();
      return true;
    } on LlmProviderKeyStorageException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// [requireVoiceStatus] makes an unreadable voice key fail the whole read,
  /// which is what a fresh load wants: the page must not guess the voice
  /// status. Mutations instead keep the previous value, because their own
  /// result must survive a transient voice-key failure.
  Future<_Snapshot> _readSnapshot({bool requireVoiceStatus = false}) async {
    final profiles = await _repository.listProfiles(_space);
    final active = await _repository.activeProfile(_space);
    final bool voiceConfigured;
    if (requireVoiceStatus) {
      final apiKey = await _voiceKeyStore.read(_space);
      voiceConfigured = apiKey != null && apiKey.trim().isNotEmpty;
    } else {
      voiceConfigured = await _readVoiceConfigured();
    }
    return _Snapshot(
      profiles: profiles,
      activeProfileId: active?.id,
      voiceConfigured: voiceConfigured,
    );
  }

  Future<bool> _readVoiceConfigured() async {
    try {
      final apiKey = await _voiceKeyStore.read(_space);
      return apiKey != null && apiKey.trim().isNotEmpty;
    } on MimoKeyStorageException {
      // A transient voice-key read failure must not discard the text state.
      return state.voiceConfigured;
    }
  }

  LlmSettingsState _stateFrom(
    _Snapshot snapshot, {
    required bool loading,
    required String? notice,
  }) {
    return state.copyWith(
      loading: loading,
      busy: false,
      testingConnection: false,
      profiles: snapshot.profiles,
      activeProfileId: snapshot.activeProfileId,
      voiceConfigured: snapshot.voiceConfigured,
      notice: notice,
    );
  }

  /// Reports a failure and refreshes the visible snapshot, so the page keeps
  /// showing what is actually stored after a rejected operation.
  Future<void> _fail(String notice) async {
    if (!mounted) {
      return;
    }
    _Snapshot? snapshot;
    try {
      snapshot = await _readSnapshot();
    } catch (_) {
      snapshot = null;
    }
    if (!mounted) {
      return;
    }
    state = snapshot == null
        ? state.copyWith(
            loading: false,
            busy: false,
            testingConnection: false,
            notice: notice,
          )
        : _stateFrom(snapshot, loading: false, notice: notice);
  }

  /// Failure path for an operation whose own read already failed; reading again
  /// would only repeat the same error.
  void _failFast(String notice) {
    if (!mounted) {
      return;
    }
    state = state.copyWith(
      loading: false,
      busy: false,
      testingConnection: false,
      notice: notice,
    );
  }
}
