import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_engine_config.dart';

import '../data/llm_provider_key_store.dart';
import '../data/llm_provider_repository.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';

const Object _unset = Object();

/// Fixed, key-free copy. A notice must never echo a key, a request body or a
/// provider response, so every failure path reuses one of these strings.
const String _loadFailedNotice = '读取失败，请稍后重试';
const String _saveFailedNotice = '保存失败，请稍后重试';
const String _invalidProfileNotice = '配置信息无效，请检查输入';
const String _keyWriteFailedNotice = 'API Key 保存失败，配置已保存但不含 Key';
const String _keyDeleteFailedNotice = 'API Key 删除失败，配置已保留';
const String _keyClearFailedNotice = 'API Key 清除失败，请稍后重试';
const String _profileMissingNotice = '配置不存在，无法操作';

/// Snapshot of everything the settings page renders for one space.
class LlmSettingsState {
  const LlmSettingsState({
    this.loading = true,
    this.busy = false,
    this.profiles = const [],
    this.activeProfileId,
    this.notice,
  });

  final bool loading;
  final bool busy;

  /// Stored profiles in repository order. They never contain an API key.
  final List<LlmProfile> profiles;

  /// Null means "no active profile"; the UI must then block text AI instead of
  /// falling back to another profile.
  final String? activeProfileId;

  /// Fixed, key-free status message.
  final String? notice;

  LlmSettingsState copyWith({
    bool? loading,
    bool? busy,
    List<LlmProfile>? profiles,
    Object? activeProfileId = _unset,
    Object? notice = _unset,
  }) {
    return LlmSettingsState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      profiles: profiles ?? this.profiles,
      activeProfileId: identical(activeProfileId, _unset)
          ? this.activeProfileId
          : activeProfileId as String?,
      notice: identical(notice, _unset) ? this.notice : notice as String?,
    );
  }
}

class _Snapshot {
  const _Snapshot({required this.profiles, required this.activeProfileId});

  final List<LlmProfile> profiles;
  final String? activeProfileId;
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
    required this._space,
    this.onDataChanged,
  }) : super(const LlmSettingsState());

  final LlmProviderRepository _repository;
  final LlmProviderKeyStore _keyStore;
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
      await _repository.ensureBuiltInMimo(_space);
      final snapshot = await _readSnapshot();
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
      final draftInput = input.copyWith(isReady: makeActive, isArchived: false);
      final existing = existingId == null || existingId.isEmpty
          ? null
          : await _repository.findProfile(_space, existingId);
      final targetChanged =
          existing != null &&
          _credentialTargetIdentity(existing.toInput()) !=
              _credentialTargetIdentity(draftInput);
      if (makeActive && _requiresCredential(draftInput)) {
        var reusable = false;
        if (trimmedKey == null || trimmedKey.isEmpty) {
          reusable =
              existing != null &&
              !targetChanged &&
              (await _keyStore.hasKey(_space, existing.id));
        }
        if (!reusable && (trimmedKey == null || trimmedKey.isEmpty)) {
          await _fail('请先填写该地址所需的 API Key');
          return;
        }
      }

      final profile = existingId == null || existingId.isEmpty
          ? await _repository.createProfile(_space, draftInput)
          : await _repository.updateProfile(_space, existingId, draftInput);
      if (targetChanged && !makeActive && profile.id == existing.id) {
        await _keyStore.delete(_space, profile.id);
      }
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
      state = _stateFrom(
        snapshot,
        loading: false,
        notice: makeActive ? '配置已保存并启用' : '草稿已保存',
      );
    } on ArgumentError {
      await _fail(_invalidProfileNotice);
    } on LlmProviderKeyStorageException {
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
      final profile = await _repository.findProfile(_space, id);
      if (profile == null || profile.isArchived || !profile.isReady) {
        await _fail(_profileMissingNotice);
        return;
      }
      if (_requiresCredential(profile.toInput()) &&
          !await _keyStore.hasKey(_space, id)) {
        await _fail('请先填写该地址所需的 API Key');
        return;
      }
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

  /// Referenced profiles are archived so historical sessions keep resolving.
  /// Unreferenced profiles delete their key first, then the row.
  Future<void> deleteProfile(String id) async {
    if (_operationInFlight) {
      return;
    }

    _operationInFlight = true;
    state = state.copyWith(loading: false, busy: true, notice: null);
    try {
      final referenced = await _repository.isReferenced(_space, id);
      if (referenced) {
        await _repository.archiveProfile(_space, id);
        _markDataChanged();
        final snapshot = await _readSnapshot();
        if (!mounted) {
          return;
        }
        state = _stateFrom(snapshot, loading: false, notice: '配置已归档，历史会话仍可读取');
        return;
      }
      final keyDeleted = await _deleteSecureKey(id);
      if (!keyDeleted) {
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

  bool _requiresCredential(LlmProfileInput input) =>
      (input.authValueTemplate?.contains('{{apiKey}}') ?? false);

  String _credentialTargetIdentity(LlmProfileInput input) {
    final endpoint = CloudEndpoint(
      baseUrl: input.baseUrl,
      path: input.endpointPath,
    );
    final auth = input.authHeaderName == null || input.authValueTemplate == null
        ? const CloudAuthConfig.none()
        : CloudAuthConfig.header(
            headerName: input.authHeaderName!,
            valueTemplate: input.authValueTemplate!,
          );
    return '${endpoint.normalizedKey}|${auth.normalizedKey}';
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

  Future<_Snapshot> _readSnapshot() async {
    final profiles = await _repository.listProfiles(_space);
    final active = await _repository.activeProfile(_space);
    return _Snapshot(profiles: profiles, activeProfileId: active?.id);
  }

  LlmSettingsState _stateFrom(
    _Snapshot snapshot, {
    required bool loading,
    required String? notice,
  }) {
    return state.copyWith(
      loading: loading,
      busy: false,
      profiles: snapshot.profiles,
      activeProfileId: snapshot.activeProfileId,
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
        ? state.copyWith(loading: false, busy: false, notice: notice)
        : _stateFrom(snapshot, loading: false, notice: notice);
  }

  /// Failure path for an operation whose own read already failed; reading again
  /// would only repeat the same error.
  void _failFast(String notice) {
    if (!mounted) {
      return;
    }
    state = state.copyWith(loading: false, busy: false, notice: notice);
  }
}
