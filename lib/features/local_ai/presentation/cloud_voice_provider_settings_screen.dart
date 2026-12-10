import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/cloud_voice_settings_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/fish_asr_model.dart';
import '../domain/fish_voice.dart';
import '../domain/space_id.dart';
import '../domain/tts_usage_defaults.dart';
import 'fish_voice_library_screen.dart';
import 'voice_library_screen.dart';
import 'widgets/llm_profile_editor_sheet.dart';

class CloudVoiceProviderSettingsScreen extends ConsumerStatefulWidget {
  const CloudVoiceProviderSettingsScreen({
    super.key,
    required this.modality,
    this.space,
  });

  static const String route = '/local-ai/settings/voice';
  static const String asrRoute = '$route?modality=asr';

  final AiModality modality;
  final SpaceId? space;

  @override
  ConsumerState<CloudVoiceProviderSettingsScreen> createState() =>
      _CloudVoiceProviderSettingsScreenState();
}

class _CloudVoiceProviderSettingsScreenState
    extends ConsumerState<CloudVoiceProviderSettingsScreen> {
  late final SpaceId _space;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref
          .read(
            cloudVoiceSettingsControllerProvider((_space, widget.modality))
                .notifier,
          )
          .load();
    });
  }

  bool get _isAsr => widget.modality == AiModality.asr;

  CloudVoiceSettingsController get _controller => ref.read(
    cloudVoiceSettingsControllerProvider((_space, widget.modality)).notifier,
  );

  Future<void> _openEditor(CloudProviderConfig config) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _CloudVoiceEditorSheet(
        space: _space,
        modality: widget.modality,
        config: config,
      ),
    );
  }

  void _openVoiceLibrary({CloudAdapterType? adapter}) {
    final route = adapter == CloudAdapterType.fishTts
        ? FishVoiceLibraryScreen.route
        : VoiceLibraryScreen.route;
    context.push(route);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(
      cloudVoiceSettingsControllerProvider((_space, widget.modality)),
    );
    final tokens = context.tokens;
    final title = _isAsr ? '语音识别' : '语音合成';
    final active = state.configs
        .where((config) => config.id == state.activeId)
        .firstOrNull;
    final chatDefault = _configForAdapter(state.configs, state.chatTtsDefault);
    final pronunciationDefault = _configForAdapter(
      state.configs,
      state.pronunciationTtsDefault,
    );
    return Scaffold(
      key: Key('cloud-voice-settings-${widget.modality.name}'),
      appBar: AppBar(title: Text(title)),
      body: SafeArea(
        child: state.loading
            ? const LoadingView(message: '正在读取云端配置…')
            : ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  AppSpacing.xxl,
                ),
                children: [
                  AppCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isAsr ? '录音上传目标' : '语音合成默认设置',
                          style: AppType.headline.copyWith(color: tokens.ink),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          _isAsr
                              ? '下次开始录音时生效；录音期间切换不会改变本次上传地址。'
                              : 'AI 对话和单词发音分别使用独立默认配置；已有对话继续使用自己的快照。',
                          style: AppType.body.copyWith(color: tokens.inkSoft),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          _isAsr
                              ? '当前版本提供已适配的 MiMo 和 Fish Audio 语音识别。'
                              : '当前版本仅提供已适配的 MiMo 和 Fish Audio。',
                          style: AppType.caption.copyWith(
                            color: tokens.inkSoft,
                          ),
                        ),
                        if (_isAsr && active != null) ...[
                          const SizedBox(height: AppSpacing.md),
                          Text(
                            '默认：${active.displayName}',
                            style: AppType.body.copyWith(
                              color: tokens.primaryText,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        if (_isAsr && active != null) ...[
                          const SizedBox(height: AppSpacing.md),
                          OutlinedButton(
                            key: const Key('cloud-voice-deactivate'),
                            onPressed: state.busy
                                ? null
                                : _controller.deactivate,
                            child: const Text('停用默认'),
                          ),
                        ],
                        if (!_isAsr) ...[
                          const SizedBox(height: AppSpacing.lg),
                          _TtsDefaultSelector(
                            key: const Key('tts-chat-default'),
                            label: 'AI 对话语音',
                            value: state.chatTtsDefault,
                            configs: state.configs,
                            busy: state.busy,
                            onChanged: (adapter) {
                              if (adapter == null) {
                                _controller.clearTtsDefault(CloudTtsUsage.chat);
                              } else {
                                _controller.setTtsDefault(
                                  CloudTtsUsage.chat,
                                  adapter,
                                );
                              }
                            },
                          ),
                          const SizedBox(height: AppSpacing.md),
                          _TtsDefaultSelector(
                            key: const Key('tts-pronunciation-default'),
                            label: '单词发音',
                            value: state.pronunciationTtsDefault,
                            configs: state.configs,
                            busy: state.busy,
                            onChanged: (adapter) {
                              if (adapter == null) {
                                _controller.clearTtsDefault(
                                  CloudTtsUsage.pronunciation,
                                );
                              } else {
                                _controller.setTtsDefault(
                                  CloudTtsUsage.pronunciation,
                                  adapter,
                                );
                              }
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (state.notice case final notice?) ...[
                    const SizedBox(height: AppSpacing.md),
                    LlmStatusBanner(
                      message: notice,
                      isError:
                          notice.contains('失败') ||
                          notice.contains('不完整') ||
                          notice.contains('请先') ||
                          notice.contains('尚未'),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  if (state.configs.isEmpty)
                    const EmptyView(
                      title: '暂无可用的内置语音配置',
                      message: '请稍后重试或更新应用。',
                    )
                  else
                    for (final config in state.configs)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: _CloudVoiceConfigCard(
                          config: config,
                          activeId: _isAsr ? state.activeId : null,
                          chatDefaultId: chatDefault?.id,
                          pronunciationDefaultId: pronunciationDefault?.id,
                          credentialReady: state.credentialReadyIds.contains(
                            config.id,
                          ),
                          busy: state.busy,
                          onActivate: _isAsr
                              ? () => _controller.activate(config.id)
                              : null,
                          onEdit: () => _openEditor(config),
                          onManageVoices: !_isAsr
                              ? () => _openVoiceLibrary(
                                  adapter: config.adapterType,
                                )
                              : null,
                        ),
                      ),
                ],
              ),
      ),
    );
  }
}

CloudProviderConfig? _configForAdapter(
  List<CloudProviderConfig> configs,
  CloudAdapterType? adapter,
) {
  if (adapter == null) {
    return null;
  }
  return configs.where((config) => config.adapterType == adapter).firstOrNull;
}

class _TtsDefaultSelector extends StatelessWidget {
  const _TtsDefaultSelector({
    super.key,
    required this.label,
    required this.value,
    required this.configs,
    required this.busy,
    required this.onChanged,
  });

  final String label;
  final CloudAdapterType? value;
  final List<CloudProviderConfig> configs;
  final bool busy;
  final ValueChanged<CloudAdapterType?> onChanged;

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      isEmpty: value == null,
      child: DropdownButtonHideUnderline(
        child: DropdownButton<CloudAdapterType?>(
          value: value,
          isExpanded: true,
          isDense: true,
          items: [
            const DropdownMenuItem<CloudAdapterType?>(
              value: null,
              child: Text('未设置'),
            ),
            for (final adapter in CloudBuiltInConfigs.userSelectableTtsAdapters)
              DropdownMenuItem<CloudAdapterType?>(
                value: adapter,
                child: Text(
                  _configForAdapter(configs, adapter)?.displayName ??
                      _providerLabel(adapter),
                ),
              ),
          ],
          onChanged: busy ? null : onChanged,
        ),
      ),
    );
  }
}

class _CloudVoiceConfigCard extends StatelessWidget {
  const _CloudVoiceConfigCard({
    required this.config,
    required this.activeId,
    required this.chatDefaultId,
    required this.pronunciationDefaultId,
    required this.credentialReady,
    required this.busy,
    required this.onActivate,
    required this.onEdit,
    this.onManageVoices,
  });

  final CloudProviderConfig config;
  final String? activeId;
  final String? chatDefaultId;
  final String? pronunciationDefaultId;
  final bool credentialReady;
  final bool busy;
  final VoidCallback? onActivate;
  final VoidCallback onEdit;
  final VoidCallback? onManageVoices;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final active = config.id == activeId;
    final isChatDefault = config.id == chatDefaultId;
    final isPronunciationDefault = config.id == pronunciationDefaultId;
    return AppCard(
      key: Key('voice-provider-${config.adapterType.wire}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  config.displayName,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  if (config.isArchived)
                    Text(
                      '已归档',
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    )
                  else if (!config.isReady)
                    Text(
                      '草稿',
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    ),
                  if (active || isChatDefault || isPronunciationDefault)
                    Text(
                      [
                        if (active) '默认',
                        if (isChatDefault) 'AI 对话默认',
                        if (isPronunciationDefault) '单词发音默认',
                      ].join(' · '),
                      style: AppType.caption.copyWith(
                        color: tokens.primaryText,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${_providerLabel(config.adapterType)} · ${config.modelName}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            credentialReady ? 'API 凭证已保存在本机安全存储' : '需要先填写 API Key',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              if (onActivate != null && !active)
                FilledButton(
                  key: Key('cloud-voice-activate-${config.id}'),
                  onPressed: busy ? null : onActivate,
                  child: const Text('设为默认'),
                ),
              if (onManageVoices != null)
                OutlinedButton.icon(
                  key: Key('voice-library-${config.id}'),
                  onPressed: busy ? null : onManageVoices,
                  icon: const Icon(Icons.library_music_outlined, size: 18),
                  label: const Text('管理声音'),
                ),
              OutlinedButton(
                key: Key('cloud-voice-edit-${config.id}'),
                onPressed: busy ? null : onEdit,
                child: Text(credentialReady ? '更新凭证' : '填写凭证'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _providerLabel(CloudAdapterType adapter) {
  return switch (adapter) {
    CloudAdapterType.mimoAsr => 'MiMo ASR',
    CloudAdapterType.fishAsr => 'Fish Audio ASR',
    CloudAdapterType.mimoTts => 'MiMo TTS',
    CloudAdapterType.fishTts => 'Fish Audio',
    _ => adapter.wire,
  };
}

class _CloudVoiceEditorSheet extends ConsumerStatefulWidget {
  const _CloudVoiceEditorSheet({
    required this.space,
    required this.modality,
    required this.config,
  });

  final SpaceId space;
  final AiModality modality;
  final CloudProviderConfig config;

  @override
  ConsumerState<_CloudVoiceEditorSheet> createState() =>
      _CloudVoiceEditorSheetState();
}

class _CloudVoiceEditorSheetState
    extends ConsumerState<_CloudVoiceEditorSheet> {
  final TextEditingController _apiKey = TextEditingController();
  Future<List<FishVoice>>? _fishVoices;
  String? _defaultVoiceId;
  late FishAsrModel _fishAsrModel;
  bool _copyFishTtsKey = false;
  String? _validationError;
  bool _saving = false;

  CloudVoiceSettingsController get _controller => ref.read(
    cloudVoiceSettingsControllerProvider((widget.space, widget.modality))
        .notifier,
  );

  @override
  void initState() {
    super.initState();
    _defaultVoiceId = widget.config.extraParams['defaultVoiceId'] as String?;
    _fishAsrModel =
        FishAsrModel.tryParse(widget.config.modelName) ??
        FishAsrModel.transcribe2Pro;
    if (widget.config.adapterType == CloudAdapterType.fishTts) {
      _fishVoices = ref
          .read(fishVoiceRepositoryProvider)
          .listVoices(widget.space);
    }
  }

  @override
  void dispose() {
    _apiKey.dispose();
    super.dispose();
  }

  CloudProviderConfig _buildConfig() {
    final extraParams = <String, Object?>{...widget.config.extraParams};
    if (widget.config.adapterType == CloudAdapterType.fishTts) {
      if (_defaultVoiceId == null) {
        extraParams.remove('defaultVoiceId');
      } else {
        extraParams['defaultVoiceId'] = _defaultVoiceId;
      }
    }
    return widget.config.copyWith(
      modelName: widget.config.adapterType == CloudAdapterType.fishAsr
          ? _fishAsrModel.wire
          : widget.config.modelName,
      extraParams: extraParams,
      isArchived: false,
      isReady: true,
    );
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _validationError = null;
    });
    try {
      final saved = await _controller.saveAndActivate(
        _buildConfig(),
        apiKey: _apiKey.text,
        copyFishTtsKey: _copyFishTtsKey,
      );
      if (saved == null) {
        if (mounted) {
          setState(() {
            _validationError = _controller.notice ?? '保存失败，请稍后重试';
          });
        }
        return;
      }
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final settingsState = ref.watch(
      cloudVoiceSettingsControllerProvider((widget.space, widget.modality)),
    );
    final canCopyFishTtsKey =
        widget.config.adapterType == CloudAdapterType.fishAsr &&
        settingsState.canCopyFishTtsCredential;
    final hasFishAsrKey = settingsState.credentialReadyIds.contains(
      widget.config.id,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.9,
        ),
        child: ListView(
          key: const Key('cloud-voice-editor'),
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          children: [
            Text(
              '配置 ${widget.config.displayName}',
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${_providerLabel(widget.config.adapterType)} · '
              '${widget.config.modelName}',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.md),
            _field(
              'cloud-voice-api-key',
              _apiKey,
              'API Key',
              obscureText: true,
              helper: '留空时复用已保存且仍匹配的凭证。',
            ),
            if (widget.config.adapterType == CloudAdapterType.fishTts)
              FutureBuilder<List<FishVoice>>(
                future: _fishVoices,
                builder: (context, snapshot) {
                  final voices = snapshot.data ?? const <FishVoice>[];
                  return DropdownButtonFormField<String>(
                    key: const Key('fish-default-voice'),
                    initialValue: _defaultVoiceId,
                    decoration: const InputDecoration(labelText: '独立朗读默认音色'),
                    items: [
                      const DropdownMenuItem(value: null, child: Text('清除默认')),
                      for (final voice in voices)
                        DropdownMenuItem(
                          value: voice.referenceId,
                          child: Text(voice.name),
                        ),
                    ],
                    onChanged: (value) =>
                        setState(() => _defaultVoiceId = value),
                  );
                },
              ),
            if (widget.config.adapterType == CloudAdapterType.fishAsr) ...[
              DropdownButtonFormField<FishAsrModel>(
                key: const Key('cloud-voice-fish-model'),
                initialValue: _fishAsrModel,
                decoration: const InputDecoration(labelText: '模型'),
                items: [
                  const DropdownMenuItem(
                    value: FishAsrModel.transcribe2Pro,
                    child: Text('transcribe-2-pro（推荐）'),
                  ),
                  const DropdownMenuItem(
                    value: FishAsrModel.transcribe1Pro,
                    child: Text('transcribe-1-pro（上一代）'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() => _fishAsrModel = value);
                  }
                },
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '选择 transcribe-1-pro 时，文本清理和数字格式控制弱于推荐模型。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              if (canCopyFishTtsKey)
                CheckboxListTile(
                  key: const Key('cloud-voice-copy-fish-tts-key'),
                  value: _copyFishTtsKey,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(
                    hasFishAsrKey
                        ? '用当前 Fish Audio TTS Key 覆盖 ASR Key'
                        : '复制当前 Fish Audio TTS Key',
                  ),
                  subtitle: const Text('仅在勾选后执行一次，不建立持续同步。'),
                  onChanged: (value) {
                    setState(() => _copyFishTtsKey = value ?? false);
                  },
                ),
            ],
            if (widget.modality == AiModality.tts) ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                widget.config.adapterType == CloudAdapterType.mimoTts
                    ? 'MiMo 会按文本中的情绪与角色标记派发合成。'
                    : 'Fish Audio 使用声音库中的 reference_id；切换默认不影响已有对话。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ],
            if (_validationError case final error?) ...[
              const SizedBox(height: AppSpacing.md),
              LlmStatusBanner(message: error, isError: true),
            ],
            const SizedBox(height: AppSpacing.lg),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: FilledButton(
                    key: const Key('cloud-voice-save-activate'),
                    onPressed: _saving ? null : _save,
                    child: Text(
                      _saving
                          ? '正在保存…'
                          : widget.modality == AiModality.asr
                          ? '保存并设为默认'
                          : '保存',
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _field(
    String key,
    TextEditingController controller,
    String label, {
    bool obscureText = false,
    String? helper,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: TextField(
        key: Key(key),
        controller: controller,
        obscureText: obscureText,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(labelText: label, helperText: helper),
      ),
    );
  }
}
