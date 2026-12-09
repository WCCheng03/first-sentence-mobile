import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_config_repository.dart';
import '../../../core/ai/cloud_credential_store.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../domain/space_id.dart';

const Object _voiceUnset = Object();

class CloudVoiceSettingsState {
  const CloudVoiceSettingsState({
    this.loading = true,
    this.busy = false,
    this.configs = const <CloudProviderConfig>[],
    this.activeId,
    this.notice,
  });

  final bool loading;
  final bool busy;
  final List<CloudProviderConfig> configs;
  final String? activeId;
  final String? notice;

  CloudVoiceSettingsState copyWith({
    bool? loading,
    bool? busy,
    List<CloudProviderConfig>? configs,
    Object? activeId = _voiceUnset,
    Object? notice = _voiceUnset,
  }) {
    return CloudVoiceSettingsState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      configs: configs ?? this.configs,
      activeId: identical(activeId, _voiceUnset)
          ? this.activeId
          : activeId as String?,
      notice: identical(notice, _voiceUnset) ? this.notice : notice as String?,
    );
  }
}

class CloudVoiceSettingsController
    extends StateNotifier<CloudVoiceSettingsState> {
  factory CloudVoiceSettingsController({
    required CloudConfigRepository repository,
    required CloudCredentialStore credentials,
    required SpaceId space,
    required AiModality modality,
    void Function()? onDataChanged,
  }) {
    return CloudVoiceSettingsController._(
      repository,
      credentials,
      space,
      modality,
      onDataChanged,
    );
  }

  CloudVoiceSettingsController._(
    this._repository,
    this._credentials,
    this._space,
    this._modality,
    this.onDataChanged,
  ) : super(const CloudVoiceSettingsState());

  final CloudConfigRepository _repository;
  final CloudCredentialStore _credentials;
  final SpaceId _space;
  final AiModality _modality;
  final void Function()? onDataChanged;

  bool _inFlight = false;
  bool _changed = false;

  String get _loadFailed => '读取失败，请稍后重试';
  String get _saveFailed => '保存失败，请稍后重试';
  String get _invalid => '配置信息不完整，请检查地址、模型和凭证';
  String get _missingCredential => '请先填写该地址所需的凭证';
  String get _archived => '配置已归档，当前对话仍可读取';

  Future<void> load() async {
    if (_inFlight) {
      return;
    }
    _inFlight = true;
    state = state.copyWith(loading: true, notice: null);
    try {
      final configs = await _repository.list(
        _space,
        _modality,
        includeArchived: true,
      );
      final active = await _repository.active(_space, _modality);
      if (!mounted) {
        return;
      }
      state = state.copyWith(
        loading: false,
        busy: false,
        configs: configs,
        activeId: active?.id,
        notice: null,
      );
    } catch (_) {
      if (mounted) {
        state = state.copyWith(
          loading: false,
          busy: false,
          notice: _loadFailed,
        );
      }
    } finally {
      _inFlight = false;
    }
  }

  Future<CloudProviderConfig?> saveDraft(CloudProviderConfig config) async {
    if (_inFlight) {
      return null;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    try {
      final existing = await _repository.find(config.ref);
      final saved = await _repository.save(
        config.copyWith(isArchived: false, isReady: false),
      );
      if (existing != null &&
          saved.id == existing.id &&
          existing.credentialTargetIdentity != saved.credentialTargetIdentity) {
        await _credentials.clear(saved.ref);
      }
      _changed = true;
      await _refresh(notice: '草稿已保存，尚未启用');
      return saved;
    } on ArgumentError {
      _notice(_invalid);
      return null;
    } catch (_) {
      _notice(_saveFailed);
      return null;
    } finally {
      _flushChanged();
      _inFlight = false;
    }
  }

  Future<CloudProviderConfig?> saveAndActivate(
    CloudProviderConfig config, {
    String? apiKey,
  }) async {
    if (_inFlight) {
      return null;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    final typedKey = _trim(apiKey);
    try {
      final existing = await _repository.find(config.ref);
      final matchingExisting =
          existing != null &&
          !existing.isArchived &&
          existing.credentialTargetIdentity == config.credentialTargetIdentity;
      final reusable = matchingExisting
          ? await _credentials.readFor(CloudEngineSnapshot.fromConfig(existing))
          : null;
      if (config.auth.requiresCredential &&
          typedKey == null &&
          (reusable == null || reusable.isEmpty)) {
        _notice(_missingCredential);
        return null;
      }

      var ready = config.copyWith(isArchived: false, isReady: true);
      if (config.auth.mode == CloudAuthMode.none) {
        ready = ready.copyWith(isReady: true);
      }
      final saved = await _repository.save(ready);
      if (typedKey != null) {
        await _credentials.write(saved, typedKey);
      }
      await _repository.activateReady(saved.ref);
      _changed = true;
      await _refresh(notice: '已启用');
      return saved;
    } on ArgumentError {
      _notice(_invalid);
      return null;
    } on CloudCredentialStorageException {
      _notice(_saveFailed);
      return null;
    } catch (_) {
      _notice(_saveFailed);
      return null;
    } finally {
      _flushChanged();
      _inFlight = false;
    }
  }

  Future<void> activate(String id) async {
    if (_inFlight) {
      return;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    try {
      final ref = CloudConfigRef(space: _space, modality: _modality, id: id);
      final config = await _repository.find(ref);
      if (config == null) {
        _notice(_invalid);
        return;
      }
      if (config.auth.requiresCredential) {
        final key = await _credentials.readFor(
          CloudEngineSnapshot.fromConfig(config),
        );
        if (key == null || key.trim().isEmpty) {
          _notice(_missingCredential);
          return;
        }
      }
      await _repository.activateReady(ref);
      _changed = true;
      await _refresh(notice: '已启用');
    } on ArgumentError {
      _notice(_invalid);
    } catch (_) {
      _notice(_saveFailed);
    } finally {
      _flushChanged();
      _inFlight = false;
    }
  }

  Future<void> deactivate() async {
    if (_inFlight) {
      return;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    try {
      await _repository.clearActive(_space, _modality);
      _changed = true;
      await _refresh(notice: '已停用');
    } catch (_) {
      _notice(_saveFailed);
    } finally {
      _flushChanged();
      _inFlight = false;
    }
  }

  Future<void> clearCredential(String id) async {
    if (_inFlight) {
      return;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    try {
      final ref = CloudConfigRef(space: _space, modality: _modality, id: id);
      await _credentials.clear(ref);
      _changed = true;
      await _refresh(notice: '凭证已清除');
    } catch (_) {
      _notice(_saveFailed);
    } finally {
      _flushChanged();
      _inFlight = false;
    }
  }

  Future<void> archiveOrDelete(String id) async {
    if (_inFlight) {
      return;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    try {
      await _repository.archiveOrDelete(
        CloudConfigRef(space: _space, modality: _modality, id: id),
      );
      _changed = true;
      await _refresh(notice: _archived);
    } catch (_) {
      _notice(_saveFailed);
    } finally {
      _flushChanged();
      _inFlight = false;
    }
  }

  Future<void> _refresh({required String notice}) async {
    final configs = await _repository.list(
      _space,
      _modality,
      includeArchived: true,
    );
    final active = await _repository.active(_space, _modality);
    if (!mounted) {
      return;
    }
    state = state.copyWith(
      loading: false,
      busy: false,
      configs: configs,
      activeId: active?.id,
      notice: notice,
    );
  }

  void _notice(String notice) {
    if (!mounted) {
      return;
    }
    state = state.copyWith(loading: false, busy: false, notice: notice);
  }

  void _flushChanged() {
    if (_changed) {
      _changed = false;
      onDataChanged?.call();
    }
  }

  String? _trim(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}
