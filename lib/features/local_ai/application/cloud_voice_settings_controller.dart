import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ai/cloud_config_repository.dart';
import '../../../core/ai/cloud_credential_store.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../data/tts_usage_defaults_repository.dart';
import '../domain/space_id.dart';
import '../domain/tts_usage_defaults.dart';

const Object _voiceUnset = Object();

class CloudVoiceSettingsState {
  const CloudVoiceSettingsState({
    this.loading = true,
    this.busy = false,
    this.configs = const <CloudProviderConfig>[],
    this.credentialReadyIds = const <String>{},
    this.activeId,
    this.chatTtsDefault,
    this.pronunciationTtsDefault,
    this.canCopyFishTtsCredential = false,
    this.notice,
  });

  final bool loading;
  final bool busy;
  final List<CloudProviderConfig> configs;
  final Set<String> credentialReadyIds;
  final String? activeId;
  final CloudAdapterType? chatTtsDefault;
  final CloudAdapterType? pronunciationTtsDefault;
  final bool canCopyFishTtsCredential;
  final String? notice;

  CloudAdapterType? defaultFor(CloudTtsUsage usage) {
    return switch (usage) {
      CloudTtsUsage.chat => chatTtsDefault,
      CloudTtsUsage.pronunciation => pronunciationTtsDefault,
    };
  }

  CloudVoiceSettingsState copyWith({
    bool? loading,
    bool? busy,
    List<CloudProviderConfig>? configs,
    Set<String>? credentialReadyIds,
    Object? activeId = _voiceUnset,
    Object? chatTtsDefault = _voiceUnset,
    Object? pronunciationTtsDefault = _voiceUnset,
    bool? canCopyFishTtsCredential,
    Object? notice = _voiceUnset,
  }) {
    return CloudVoiceSettingsState(
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      configs: configs ?? this.configs,
      credentialReadyIds: credentialReadyIds ?? this.credentialReadyIds,
      activeId: identical(activeId, _voiceUnset)
          ? this.activeId
          : activeId as String?,
      chatTtsDefault: identical(chatTtsDefault, _voiceUnset)
          ? this.chatTtsDefault
          : chatTtsDefault as CloudAdapterType?,
      pronunciationTtsDefault: identical(pronunciationTtsDefault, _voiceUnset)
          ? this.pronunciationTtsDefault
          : pronunciationTtsDefault as CloudAdapterType?,
      canCopyFishTtsCredential:
          canCopyFishTtsCredential ?? this.canCopyFishTtsCredential,
      notice: identical(notice, _voiceUnset) ? this.notice : notice as String?,
    );
  }
}

class CloudVoiceSettingsController
    extends StateNotifier<CloudVoiceSettingsState> {
  factory CloudVoiceSettingsController({
    required CloudConfigRepository repository,
    required CloudCredentialStore credentials,
    required TtsUsageDefaultsRepository ttsDefaults,
    required SpaceId space,
    required AiModality modality,
    void Function()? onDataChanged,
  }) {
    return CloudVoiceSettingsController._(
      repository,
      credentials,
      ttsDefaults,
      space,
      modality,
      onDataChanged,
    );
  }

  CloudVoiceSettingsController._(
    this._repository,
    this._credentials,
    this._ttsDefaults,
    this._space,
    this._modality,
    this.onDataChanged,
  ) : super(const CloudVoiceSettingsState());

  final CloudConfigRepository _repository;
  final CloudCredentialStore _credentials;
  final TtsUsageDefaultsRepository _ttsDefaults;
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
  String get _unsupported => '该语音厂商尚未由当前版本适配';

  String? get notice => state.notice;

  Future<void> load() async {
    if (_inFlight) {
      return;
    }
    _inFlight = true;
    state = state.copyWith(loading: true, notice: null);
    try {
      await _repository.ensureBuiltIns(_space);
      final configs = _supportedConfigs(
        await _repository.list(_space, _modality),
      );
      final active = await _repository.active(_space, _modality);
      final activeId = _supportedConfig(active)?.id;
      final ttsDefaults = _modality == AiModality.tts
          ? await _ttsDefaults.read(_space)
          : const TtsUsageDefaults();
      final credentialReadyIds = await _credentialReadyIds(configs);
      final canCopyFishTtsCredential = await _canCopyFishTtsCredential();
      if (!mounted) {
        return;
      }
      state = state.copyWith(
        loading: false,
        busy: false,
        configs: configs,
        credentialReadyIds: credentialReadyIds,
        activeId: activeId,
        chatTtsDefault: ttsDefaults.chat,
        pronunciationTtsDefault: ttsDefaults.pronunciation,
        canCopyFishTtsCredential: canCopyFishTtsCredential,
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
    if (!_isSupported(config)) {
      _notice(_unsupported);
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
    bool copyFishTtsKey = false,
  }) async {
    if (_inFlight) {
      return null;
    }
    if (!_isSupported(config)) {
      _notice(_unsupported);
      return null;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    final typedKey = _trim(apiKey);
    final shouldCopyFishTtsKey =
        copyFishTtsKey &&
        typedKey == null &&
        config.adapterType == CloudAdapterType.fishAsr;
    CloudProviderConfig? previousConfig;
    CloudProviderConfig? attemptedConfig;
    try {
      final existing = await _repository.find(config.ref);
      previousConfig = existing;
      final matchingExisting =
          existing != null &&
          !existing.isArchived &&
          existing.credentialTargetIdentity == config.credentialTargetIdentity;
      final reusable = matchingExisting
          ? await _credentials.readFor(CloudEngineSnapshot.fromConfig(existing))
          : null;
      if (config.auth.requiresCredential &&
          typedKey == null &&
          !shouldCopyFishTtsKey &&
          (reusable == null || reusable.isEmpty)) {
        _notice(_missingCredential);
        return null;
      }

      var ready = config.copyWith(isArchived: false, isReady: true);
      if (config.auth.mode == CloudAuthMode.none) {
        ready = ready.copyWith(isReady: true);
      }
      final saved = await _repository.save(ready);
      attemptedConfig = saved;
      if (typedKey != null) {
        await _credentials.write(saved, typedKey);
      } else if (shouldCopyFishTtsKey) {
        await _repository.ensureBuiltIns(_space);
        final fishTts =
            await _repository.find(
              CloudConfigRef(
                space: _space,
                modality: AiModality.tts,
                id: CloudBuiltInConfigs.fishTtsId,
              ),
            ) ??
            CloudBuiltInConfigs.fishTts(_space);
        await _credentials.copyFishTtsCredentialToAsr(
          source: fishTts,
          target: saved,
        );
      }
      if (_modality == AiModality.asr) {
        await _repository.activateReady(saved.ref);
      }
      _changed = true;
      await _refresh(notice: _modality == AiModality.asr ? '已启用' : '已保存');
      return saved;
    } on ArgumentError {
      await _restoreAfterCredentialFailure(previousConfig, attemptedConfig);
      _notice(_invalid);
      return null;
    } on CloudCredentialStorageException {
      await _restoreAfterCredentialFailure(previousConfig, attemptedConfig);
      _notice(shouldCopyFishTtsKey ? _missingCredential : _saveFailed);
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
      if (!_isSupported(config)) {
        _notice(_unsupported);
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

  Future<void> setTtsDefault(
    CloudTtsUsage usage,
    CloudAdapterType adapter,
  ) async {
    if (_modality != AiModality.tts || _inFlight) {
      return;
    }
    final config = state.configs
        .where((config) => config.adapterType == adapter)
        .firstOrNull;
    if (config == null) {
      _notice(_invalid);
      return;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    try {
      if (config.auth.requiresCredential) {
        final key = await _credentials.readFor(
          CloudEngineSnapshot.fromConfig(config),
        );
        if (key == null || key.trim().isEmpty) {
          _notice(_missingCredential);
          return;
        }
      }
      await _ttsDefaults.write(_space, usage, adapter);
      _changed = true;
      await _refresh(notice: '已设为默认');
    } catch (_) {
      _notice(_saveFailed);
    } finally {
      _flushChanged();
      _inFlight = false;
    }
  }

  Future<void> clearTtsDefault(CloudTtsUsage usage) async {
    if (_modality != AiModality.tts || _inFlight) {
      return;
    }
    _inFlight = true;
    state = state.copyWith(busy: true, notice: null);
    try {
      await _ttsDefaults.write(_space, usage, null);
      _changed = true;
      await _refresh(notice: '已清除默认');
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
    await _repository.ensureBuiltIns(_space);
    final configs = _supportedConfigs(
      await _repository.list(_space, _modality),
    );
    final active = await _repository.active(_space, _modality);
    final ttsDefaults = _modality == AiModality.tts
        ? await _ttsDefaults.read(_space)
        : const TtsUsageDefaults();
    final credentialReadyIds = await _credentialReadyIds(configs);
    final canCopyFishTtsCredential = await _canCopyFishTtsCredential();
    if (!mounted) {
      return;
    }
    state = state.copyWith(
      loading: false,
      busy: false,
      configs: configs,
      credentialReadyIds: credentialReadyIds,
      activeId: _supportedConfig(active)?.id,
      chatTtsDefault: ttsDefaults.chat,
      pronunciationTtsDefault: ttsDefaults.pronunciation,
      canCopyFishTtsCredential: canCopyFishTtsCredential,
      notice: notice,
    );
  }

  List<CloudProviderConfig> _supportedConfigs(
    List<CloudProviderConfig> configs,
  ) {
    final order = CloudBuiltInConfigs.userSelectableVoiceAdapters(_modality);
    final supported = configs
        .where(CloudBuiltInConfigs.isBuiltInVoiceConfig)
        .toList();
    supported.sort(
      (a, b) =>
          order.indexOf(a.adapterType).compareTo(order.indexOf(b.adapterType)),
    );
    return List<CloudProviderConfig>.unmodifiable(supported);
  }

  CloudProviderConfig? _supportedConfig(CloudProviderConfig? config) {
    if (config == null || !CloudBuiltInConfigs.isBuiltInVoiceConfig(config)) {
      return null;
    }
    return config;
  }

  bool _isSupported(CloudProviderConfig config) {
    return config.modality == _modality &&
        CloudBuiltInConfigs.isBuiltInVoiceConfig(config);
  }

  Future<Set<String>> _credentialReadyIds(
    List<CloudProviderConfig> configs,
  ) async {
    final ready = <String>{};
    for (final config in configs) {
      if (!config.auth.requiresCredential) {
        ready.add(config.id);
        continue;
      }
      try {
        final value = await _credentials.readFor(
          CloudEngineSnapshot.fromConfig(config),
        );
        if (value != null && value.trim().isNotEmpty) {
          ready.add(config.id);
        }
      } catch (_) {
        // A missing or unreadable credential is reported as not configured.
      }
    }
    return Set<String>.unmodifiable(ready);
  }

  Future<bool> _canCopyFishTtsCredential() async {
    if (_modality != AiModality.asr) {
      return false;
    }
    try {
      await _repository.ensureBuiltIns(_space);
      final config =
          await _repository.find(
            CloudConfigRef(
              space: _space,
              modality: AiModality.tts,
              id: CloudBuiltInConfigs.fishTtsId,
            ),
          ) ??
          CloudBuiltInConfigs.fishTts(_space);
      final value = await _credentials.readFor(
        CloudEngineSnapshot.fromConfig(config),
      );
      return value != null && value.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> _restoreAfterCredentialFailure(
    CloudProviderConfig? previous,
    CloudProviderConfig? attempted,
  ) async {
    if (attempted == null) {
      return;
    }
    try {
      if (previous != null) {
        await _repository.save(previous);
      } else {
        await _repository.archiveOrDelete(attempted.ref);
      }
    } catch (_) {
      // The credential write already failed; keep the original error primary.
    }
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
