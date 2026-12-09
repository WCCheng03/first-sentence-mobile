import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../../core/ai/cloud_engine_config.dart';
import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/cloud_voice_settings_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/space_id.dart';
import 'voice_library_screen.dart';
import 'widgets/llm_profile_editor_sheet.dart';

class CloudVoiceProviderSettingsScreen extends ConsumerStatefulWidget {
  const CloudVoiceProviderSettingsScreen({
    super.key,
    required this.modality,
    this.space,
  });

  static const String route = '/local-ai/settings/voice';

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

  Future<void> _openEditor([CloudProviderConfig? config]) async {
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
                          _isAsr ? '录音上传目标' : '新对话默认声音',
                          style: AppType.headline.copyWith(color: tokens.ink),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          _isAsr
                              ? '下次开始录音时生效；录音期间切换不会改变本次上传地址。'
                              : '新对话创建时读取当前默认配置，已有对话继续使用自己的快照。',
                          style: AppType.body.copyWith(color: tokens.inkSoft),
                        ),
                        if (active != null) ...[
                          const SizedBox(height: AppSpacing.md),
                          Text(
                            '当前：${active.displayName}',
                            style: AppType.body.copyWith(
                              color: tokens.primaryText,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.md),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: [
                            FilledButton.icon(
                              key: const Key('cloud-voice-add'),
                              onPressed: state.busy
                                  ? null
                                  : () => _openEditor(),
                              icon: const Icon(Icons.add, size: 18),
                              label: const Text('添加配置'),
                            ),
                            if (active != null)
                              OutlinedButton(
                                key: const Key('cloud-voice-deactivate'),
                                onPressed: state.busy
                                    ? null
                                    : _controller.deactivate,
                                child: const Text('停用默认'),
                              ),
                            if (!_isAsr)
                              OutlinedButton.icon(
                                key: const Key('tts-voice-library'),
                                onPressed: () =>
                                    context.push(VoiceLibraryScreen.route),
                                icon: const Icon(
                                  Icons.library_music_outlined,
                                  size: 18,
                                ),
                                label: const Text('声音库与试听'),
                              ),
                          ],
                        ),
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
                          notice.contains('请先'),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  if (state.configs.isEmpty)
                    const EmptyView(
                      title: '还没有云端配置',
                      message: '添加一个协议配置后，才能在此模式发起云端请求。',
                    )
                  else
                    for (final config in state.configs)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: _CloudVoiceConfigCard(
                          config: config,
                          activeId: state.activeId,
                          busy: state.busy,
                          onActivate: () => _controller.activate(config.id),
                          onEdit: () => _openEditor(config),
                          onClearCredential: () =>
                              _controller.clearCredential(config.id),
                          onRemove: () =>
                              _controller.archiveOrDelete(config.id),
                        ),
                      ),
                ],
              ),
      ),
    );
  }
}

class _CloudVoiceConfigCard extends StatelessWidget {
  const _CloudVoiceConfigCard({
    required this.config,
    required this.activeId,
    required this.busy,
    required this.onActivate,
    required this.onEdit,
    required this.onClearCredential,
    required this.onRemove,
  });

  final CloudProviderConfig config;
  final String? activeId;
  final bool busy;
  final VoidCallback onActivate;
  final VoidCallback onEdit;
  final VoidCallback onClearCredential;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final active = config.id == activeId;
    final stateLabel = config.isArchived
        ? '已归档'
        : !config.isReady
        ? '草稿'
        : '可用';
    return AppCard(
      key: Key('cloud-voice-config-${config.id}'),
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
              if (active)
                Chip(
                  label: const Text('当前'),
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(color: tokens.primary),
                )
              else
                Text(
                  stateLabel,
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${config.adapterType.wire} · ${config.modelName.isEmpty ? '模型待填写' : config.modelName}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            config.endpoint.baseUrl.isEmpty
                ? '地址待填写'
                : config.endpoint.uri.toString(),
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              if (!active && !config.isArchived && config.isReady)
                FilledButton(
                  key: Key('cloud-voice-activate-${config.id}'),
                  onPressed: busy ? null : onActivate,
                  child: const Text('设为默认'),
                ),
              OutlinedButton(
                key: Key('cloud-voice-edit-${config.id}'),
                onPressed: busy ? null : onEdit,
                child: const Text('编辑'),
              ),
              TextButton(
                key: Key('cloud-voice-clear-key-${config.id}'),
                onPressed: busy ? null : onClearCredential,
                child: const Text('清除凭证'),
              ),
              TextButton(
                key: Key('cloud-voice-remove-${config.id}'),
                onPressed: busy ? null : onRemove,
                child: Text(config.isArchived ? '归档/删除' : '删除或归档'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CloudVoiceEditorSheet extends ConsumerStatefulWidget {
  const _CloudVoiceEditorSheet({
    required this.space,
    required this.modality,
    this.config,
  });

  final SpaceId space;
  final AiModality modality;
  final CloudProviderConfig? config;

  @override
  ConsumerState<_CloudVoiceEditorSheet> createState() =>
      _CloudVoiceEditorSheetState();
}

class _CloudVoiceEditorSheetState
    extends ConsumerState<_CloudVoiceEditorSheet> {
  late final TextEditingController _name;
  late final TextEditingController _baseUrl;
  late final TextEditingController _path;
  late final TextEditingController _model;
  late final TextEditingController _headerName;
  late final TextEditingController _template;
  final TextEditingController _apiKey = TextEditingController();
  late CloudAdapterType _adapter;
  late CloudAuthMode _authMode;
  String? _defaultVoiceId;
  String? _validationError;
  bool _saving = false;

  CloudVoiceSettingsController get _controller => ref.read(
    cloudVoiceSettingsControllerProvider((widget.space, widget.modality))
        .notifier,
  );

  @override
  void initState() {
    super.initState();
    final initial =
        widget.config ?? _presetFor(_adapterDefault(), widget.space);
    _adapter = initial.adapterType;
    _authMode = initial.auth.mode;
    _name = TextEditingController(text: initial.displayName);
    _baseUrl = TextEditingController(text: initial.endpoint.baseUrl);
    _path = TextEditingController(text: initial.endpoint.path);
    _model = TextEditingController(text: initial.modelName);
    _headerName = TextEditingController(
      text: initial.auth.headerName ?? 'Authorization',
    );
    _template = TextEditingController(
      text: initial.auth.valueTemplate ?? 'Bearer {{apiKey}}',
    );
    _defaultVoiceId = initial.extraParams['defaultVoiceId'] as String?;
  }

  CloudAdapterType _adapterDefault() => widget.modality == AiModality.asr
      ? CloudAdapterType.openAiTranscription
      : CloudAdapterType.mimoTts;

  CloudProviderConfig _presetFor(CloudAdapterType adapter, SpaceId space) {
    if (adapter == CloudAdapterType.mimoAsr) {
      return CloudBuiltInConfigs.mimoAsr(space)
          .copyWith(ref: _newRef(space))
          .copyWith(isReady: false);
    }
    if (adapter == CloudAdapterType.mimoTts) {
      return CloudBuiltInConfigs.mimoTts(space)
          .copyWith(ref: _newRef(space))
          .copyWith(isReady: false);
    }
    if (adapter == CloudAdapterType.fishTts) {
      return CloudBuiltInConfigs.fishTts(space)
          .copyWith(ref: _newRef(space))
          .copyWith(isReady: false);
    }
    return CloudProviderConfig(
      ref: _newRef(space),
      adapterType: adapter,
      displayName: widget.modality == AiModality.asr
          ? 'OpenAI 语音识别'
          : '自定义语音合成',
      endpoint: CloudEndpoint(
        baseUrl: widget.modality == AiModality.asr
            ? 'https://api.openai.com/v1'
            : '',
        path: widget.modality == AiModality.asr ? 'audio/transcriptions' : '',
      ),
      modelName: widget.modality == AiModality.asr ? 'whisper-1' : '',
      auth: const CloudAuthConfig.header(
        headerName: 'Authorization',
        valueTemplate: 'Bearer {{apiKey}}',
      ),
      isReady: false,
    );
  }

  CloudConfigRef _newRef(SpaceId space) {
    final existing = widget.config;
    return existing?.ref ??
        CloudConfigRef(
          space: space,
          modality: widget.modality,
          id: const Uuid().v4(),
        );
  }

  @override
  void dispose() {
    _name.dispose();
    _baseUrl.dispose();
    _path.dispose();
    _model.dispose();
    _headerName.dispose();
    _template.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  void _selectPreset(CloudAdapterType adapter) {
    final next = _presetFor(adapter, widget.space);
    setState(() {
      _adapter = adapter;
      _authMode = next.auth.mode;
      _name.text = widget.config == null
          ? next.displayName
          : '${next.displayName} 副本';
      _baseUrl.text = next.endpoint.baseUrl;
      _path.text = next.endpoint.path;
      _model.text = next.modelName;
      _headerName.text = next.auth.headerName ?? 'Authorization';
      _template.text = next.auth.valueTemplate ?? '';
      _defaultVoiceId = null;
    });
  }

  CloudProviderConfig _buildConfig({required bool ready}) {
    final ref =
        widget.config?.ref ??
        CloudConfigRef(
          space: widget.space,
          modality: widget.modality,
          id: const Uuid().v4(),
        );
    final auth = _authMode == CloudAuthMode.none
        ? const CloudAuthConfig.none()
        : CloudAuthConfig.header(
            headerName: _headerName.text.trim(),
            valueTemplate: _template.text.trim(),
          );
    return CloudProviderConfig(
      ref: ref,
      adapterType: _adapter,
      displayName: _name.text.trim().isEmpty ? '未命名配置' : _name.text.trim(),
      endpoint: CloudEndpoint(
        baseUrl: _baseUrl.text.trim(),
        path: _path.text.trim(),
      ),
      modelName: _model.text.trim(),
      auth: auth,
      extraParams: <String, Object?>{
        if (_adapter == CloudAdapterType.fishTts && _defaultVoiceId != null)
          'defaultVoiceId': _defaultVoiceId,
      },
      isArchived: false,
      isReady: ready,
    );
  }

  Future<void> _save({required bool activate}) async {
    FocusScope.of(context).unfocus();
    final config = _buildConfig(ready: activate);
    if (!activate) {
      final saved = await _controller.saveDraft(config);
      if (saved != null && mounted) Navigator.of(context).pop();
      return;
    }
    final uri = config.endpoint.uri;
    if (config.endpoint.baseUrl.isEmpty ||
        config.modelName.isEmpty ||
        (_authMode == CloudAuthMode.header &&
            (_headerName.text.trim().isEmpty ||
                _template.text.trim().isEmpty))) {
      setState(() => _validationError = '请填写地址、模型和鉴权配置');
      return;
    }
    if (widget.modality != AiModality.llm &&
        uri.scheme.toLowerCase() != 'https') {
      setState(() => _validationError = '语音配置只允许 HTTPS 地址');
      return;
    }
    setState(() {
      _saving = true;
      _validationError = null;
    });
    try {
      final saved = await _controller.saveAndActivate(
        config,
        apiKey: _apiKey.text,
      );
      if (saved != null && mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final adapters = widget.modality == AiModality.asr
        ? const [CloudAdapterType.mimoAsr, CloudAdapterType.openAiTranscription]
        : const [CloudAdapterType.mimoTts, CloudAdapterType.fishTts];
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
              widget.config == null ? '添加云端配置' : '编辑云端配置',
              style: AppType.headline.copyWith(color: tokens.ink),
            ),
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final adapter in adapters)
                  ChoiceChip(
                    key: Key('cloud-voice-preset-${adapter.wire}'),
                    label: Text(adapter.wire),
                    selected: _adapter == adapter,
                    onSelected: (_) => _selectPreset(adapter),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            _field('cloud-voice-name', _name, '名称'),
            _field('cloud-voice-base-url', _baseUrl, '服务地址'),
            _field('cloud-voice-path', _path, '接口路径'),
            _field('cloud-voice-model', _model, '模型'),
            DropdownButtonFormField<CloudAuthMode>(
              key: const Key('cloud-voice-auth-mode'),
              initialValue: _authMode,
              decoration: const InputDecoration(labelText: '鉴权方式'),
              items: const [
                DropdownMenuItem(
                  value: CloudAuthMode.header,
                  child: Text('请求头密钥'),
                ),
                DropdownMenuItem(value: CloudAuthMode.none, child: Text('无鉴权')),
              ],
              onChanged: (mode) {
                if (mode != null) setState(() => _authMode = mode);
              },
            ),
            const SizedBox(height: AppSpacing.md),
            if (_authMode == CloudAuthMode.header) ...[
              _field('cloud-voice-auth-header', _headerName, '鉴权头名称'),
              _field('cloud-voice-auth-template', _template, '鉴权值模板'),
              _field(
                'cloud-voice-api-key',
                _apiKey,
                'API Key',
                obscureText: true,
                helper: '留空时仅在地址与鉴权目标完全一致时复用已有凭证。',
              ),
            ],
            if (_adapter == CloudAdapterType.fishTts)
              FutureBuilder(
                future: ref
                    .read(fishVoiceRepositoryProvider)
                    .listVoices(widget.space),
                builder: (context, snapshot) {
                  final voices = snapshot.data ?? const [];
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
            if (widget.modality == AiModality.tts) ...[
              const SizedBox(height: AppSpacing.md),
              Text(
                _adapter == CloudAdapterType.mimoTts
                    ? 'MiMo 会按文本中的情绪与角色标记派发合成；清除默认不会删除配置。'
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
                    key: const Key('cloud-voice-save-draft'),
                    onPressed: _saving ? null : () => _save(activate: false),
                    child: const Text('保存草稿'),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: FilledButton(
                    key: const Key('cloud-voice-save-activate'),
                    onPressed: _saving ? null : () => _save(activate: true),
                    child: Text(_saving ? '正在保存…' : '保存并启用'),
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
