import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../../../core/theme.dart';
import '../application/conversation_role_library_controller.dart';
import '../application/fish_tts_settings_controller.dart';
import '../application/fish_voice_library_controller.dart';
import '../application/fish_voice_preview_controller.dart';
import '../application/local_ai_home_controller.dart';
import '../application/local_ai_providers.dart';
import '../application/mimo_voice_audition_controller.dart';
import '../application/voice_library_controller.dart';
import '../../../core/ai/cloud_engine_config.dart';
import '../data/local_voice_repository.dart';
import '../domain/conversation_role.dart';
import '../domain/fish_voice.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import '../domain/voice_preset_catalog.dart';
import 'widgets/structured_chat_form.dart';
import 'widgets/voice_cards.dart';
import 'widgets/voice_feedback.dart';

/// How the user wants to talk after picking a role.
enum _ChatModeChoice { general, structured }

enum _NewConversationStep { role, provider, voice, mode }

/// Four-stage creation flow: role, provider, provider-specific voice, then mode.
class NewConversationScreen extends ConsumerStatefulWidget {
  const NewConversationScreen({super.key, this.space});

  final SpaceId? space;

  @override
  ConsumerState<NewConversationScreen> createState() =>
      _NewConversationScreenState();
}

class _NewConversationScreenState extends ConsumerState<NewConversationScreen>
    with WidgetsBindingObserver {
  static const String _fishConfigurationMessage =
      '请选择一个可用的 Fish Audio 配置和 Fish 声音';

  late final SpaceId _space;
  late final StructuredChatFormController _structuredFormController;
  _NewConversationStep _step = _NewConversationStep.role;
  TtsProviderKind? _selectedProvider;
  String? _selectedRoleId;
  VoiceSelection? _selectedVoice;
  String? _selectedFishVoiceId;
  String? _selectedTtsConfigId;
  _ChatModeChoice? _mode;
  bool _creatingGeneral = false;
  bool _startingStructured = false;
  String? _providerError;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    WidgetsBinding.instance.addObserver(this);
    _structuredFormController = StructuredChatFormController()
      ..addListener(_onStructuredFormChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref
            .read(conversationRoleLibraryControllerProvider(_space).notifier)
            .load();
        ref.read(voiceLibraryControllerProvider(_space).notifier).load();
        ref.read(fishTtsSettingsControllerProvider(_space).notifier).load();
        ref.read(fishVoiceLibraryControllerProvider(_space).notifier).load();
        ref.read(mimoVoiceKeyControllerProvider(_space).notifier).load();
        ref.read(fishVoiceKeyControllerProvider(_space).notifier).load();
      }
    });
  }

  ConversationRoleLibraryState get _roleState =>
      ref.watch(conversationRoleLibraryControllerProvider(_space));

  VoiceLibraryState get _voiceState =>
      ref.watch(voiceLibraryControllerProvider(_space));

  FishTtsSettingsState get _fishState =>
      ref.watch(fishTtsSettingsControllerProvider(_space));

  FishVoiceLibraryState get _fishVoiceState =>
      ref.watch(fishVoiceLibraryControllerProvider(_space));

  FishVoicePreviewState get _fishPreviewState =>
      ref.watch(fishVoicePreviewControllerProvider(_space));

  MimoVoiceAuditionState get _mimoAuditionState =>
      ref.watch(mimoVoiceAuditionControllerProvider(_space));

  FishVoice? get _selectedFishVoice {
    final selectedId = _selectedFishVoiceId;
    if (selectedId == null) {
      return null;
    }
    for (final voice in _fishVoiceState.voices) {
      if (voice.id == selectedId) {
        return voice;
      }
    }
    return null;
  }

  List<CloudProviderConfig> get _ttsConfigs =>
      ref.read(cloudTtsConfigsProvider(_space)).valueOrNull ??
      const <CloudProviderConfig>[];

  CloudProviderConfig? get _selectedTtsConfig {
    final id = _selectedTtsConfigId;
    if (id == null) {
      return null;
    }
    for (final config in _ttsConfigs) {
      if (config.id == id) {
        return config;
      }
    }
    return null;
  }

  CloudEngineSnapshot? get _selectedTtsSnapshot {
    final config = _selectedTtsConfig;
    return config == null ? null : CloudEngineSnapshot.fromConfig(config);
  }

  bool get _fishConfigured =>
      !_fishVoiceState.loading &&
      _selectedTtsConfig?.adapterType == CloudAdapterType.fishTts &&
      _selectedFishVoice != null;

  bool get _mimoConfigured =>
      !_voiceState.loading &&
      _selectedTtsConfig?.adapterType == CloudAdapterType.mimoTts &&
      _selectedVoice != null;

  void _onStructuredFormChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _structuredFormController
      ..removeListener(_onStructuredFormChanged)
      ..dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _stopPreviews();
    }
  }

  void _stopPreviews() {
    unawaited(
      ref.read(mimoVoiceAuditionControllerProvider(_space).notifier).stop(),
    );
    ref.invalidate(fishVoicePreviewControllerProvider(_space));
  }

  /// Creation never falls back to the stored default role.
  String? get _selectedId {
    final state = _roleState;
    final picked = _selectedRoleId;
    if (picked != null && state.roles.any((role) => role.id == picked)) {
      return picked;
    }
    return null;
  }

  TtsExecutionContext? get _executionContext {
    final config = _selectedTtsConfig;
    if (config == null) {
      return null;
    }
    return switch (_selectedProvider) {
      TtsProviderKind.mimo
          when config.adapterType == CloudAdapterType.mimoTts =>
        const TtsExecutionContext.mimo().copyWith(
          engineSnapshot: CloudEngineSnapshot.fromConfig(config),
        ),
      TtsProviderKind.fish
          when config.adapterType == CloudAdapterType.fishTts &&
              _selectedFishVoice != null =>
        TtsExecutionContext.fish(
          model: FishTtsModel.tryParse(config.modelName) ?? FishTtsModel.s3Pro,
          referenceId: _selectedFishVoice!.referenceId,
        ).copyWith(engineSnapshot: CloudEngineSnapshot.fromConfig(config)),
      TtsProviderKind.mimo || TtsProviderKind.fish || null => null,
    };
  }

  List<ConversationRole> get _entries {
    return _roleState.roles;
  }

  Future<void> _createGeneral() async {
    final executionContext = _executionContext;
    if (_creatingGeneral || executionContext == null) {
      if (executionContext == null && mounted) {
        setState(() => _providerError = _fishConfigurationMessage);
      }
      return;
    }
    final roleId = _selectedRoleId;
    if (roleId == null) {
      if (mounted) {
        setState(() => _providerError = '请选择一个对话角色');
      }
      return;
    }
    final voiceSelection = _selectedProvider == TtsProviderKind.mimo
        ? _selectedVoice
        : null;
    if (_selectedProvider == TtsProviderKind.mimo && voiceSelection == null) {
      if (mounted) {
        setState(() => _providerError = '请选择一个声音');
      }
      return;
    }
    setState(() => _creatingGeneral = true);
    try {
      final id = await ref
          .read(localAiHomeControllerProvider(_space).notifier)
          .createGeneralChat(
            ttsContext: executionContext,
            roleId: roleId,
            voiceSelection: voiceSelection,
            fishVoiceId: _selectedProvider == TtsProviderKind.fish
                ? _selectedFishVoiceId
                : null,
          );
      if (!mounted) {
        return;
      }
      context.pushReplacement(
        '/local-ai/conversation?sessionId=${Uri.encodeQueryComponent(id)}',
      );
    } on ArgumentError catch (error) {
      if (mounted) {
        _showError(error.message?.toString() ?? '创建对话失败，请重试');
      }
    } catch (_) {
      if (mounted) {
        _showError('创建对话失败，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _creatingGeneral = false);
      }
    }
  }

  Future<void> _openRoleManagement() async {
    final roleId = await context.push<String>(
      '/local-ai/conversation-roles?returnSelection=true',
    );
    if (!mounted) {
      return;
    }
    await ref
        .read(conversationRoleLibraryControllerProvider(_space).notifier)
        .load();
    if (!mounted || roleId == null) {
      return;
    }
    final exists = ref
        .read(conversationRoleLibraryControllerProvider(_space))
        .roles
        .any((role) => role.id == roleId);
    if (exists) {
      setState(() => _selectedRoleId = roleId);
    }
  }

  Future<void> _createStructured(StructuredChatDraft draft) async {
    final ttsContext = _executionContext;
    if (ttsContext == null) {
      if (mounted) {
        setState(() => _providerError = _fishConfigurationMessage);
      }
      return;
    }
    final roleId = _selectedRoleId;
    if (roleId == null) {
      if (mounted) {
        setState(() => _providerError = '请选择一个对话角色');
      }
      return;
    }
    final voiceSelection = _selectedProvider == TtsProviderKind.mimo
        ? _selectedVoice
        : null;
    if (_selectedProvider == TtsProviderKind.mimo && voiceSelection == null) {
      if (mounted) {
        setState(() => _providerError = '请选择一个声音');
      }
      return;
    }
    // The controller only raises designingScene after an awaited role
    // resolution, so a fast double tap needs a synchronous guard here.
    if (_startingStructured) {
      return;
    }
    setState(() => _startingStructured = true);
    try {
      final id = await ref
          .read(localAiHomeControllerProvider(_space).notifier)
          .createStructuredChat(
            draft,
            ttsContext: ttsContext,
            roleId: roleId,
            voiceSelection: voiceSelection,
            fishVoiceId: _selectedProvider == TtsProviderKind.fish
                ? _selectedFishVoiceId
                : null,
          );
      if (!mounted) {
        return;
      }
      context.pushReplacement(
        '/local-ai/conversation?sessionId=${Uri.encodeQueryComponent(id)}',
      );
    } on ArgumentError catch (error) {
      if (mounted) {
        _showError(error.message?.toString() ?? '选项已更新，请重新选择');
      }
    } on StructuredChatStartException catch (error) {
      // Retryable scene/key failures are surfaced without losing the form.
      if (mounted) {
        _showError(error.message);
      }
    } finally {
      if (mounted) {
        setState(() => _startingStructured = false);
      }
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  List<CloudProviderConfig> _configsForProvider(TtsProviderKind provider) {
    final adapter = provider == TtsProviderKind.mimo
        ? CloudAdapterType.mimoTts
        : CloudAdapterType.fishTts;
    return _ttsConfigs
        .where((config) => config.adapterType == adapter && config.isReady)
        .toList(growable: false);
  }

  void _selectProvider(TtsProviderKind provider) {
    if (_selectedProvider == provider) {
      return;
    }
    _stopPreviews();
    final configs = _configsForProvider(provider);
    setState(() {
      _selectedProvider = provider;
      _selectedTtsConfigId = configs.firstOrNull?.id;
      _selectedVoice = null;
      _selectedFishVoiceId = null;
      _mode = null;
      _providerError = null;
    });
  }

  Future<void> _previewFishVoice(FishVoice voice) async {
    await ref
        .read(fishVoicePreviewControllerProvider(_space).notifier)
        .preview(voice.referenceId, engineSnapshot: _selectedTtsSnapshot);
    if (!mounted) {
      return;
    }
    final error = ref
        .read(fishVoicePreviewControllerProvider(_space))
        .errorMessage;
    if (error != null) {
      _showError(error);
    }
  }

  Future<void> _previewMimoVoice(VoiceSelection selection) async {
    await ref
        .read(mimoVoiceAuditionControllerProvider(_space).notifier)
        .preview(selection, engineSnapshot: _selectedTtsSnapshot);
    if (!mounted) {
      return;
    }
    final error = ref
        .read(mimoVoiceAuditionControllerProvider(_space))
        .errorMessage;
    if (error != null) {
      _showError(error);
    }
  }

  void _advanceFromRole() {
    if (_selectedId == null) {
      return;
    }
    setState(() {
      _providerError = null;
      _step = _NewConversationStep.provider;
    });
  }

  void _advanceFromProvider() {
    final provider = _selectedProvider;
    if (provider == null || _selectedTtsConfig == null) {
      setState(() => _providerError = '请选择一个可用的语音配置');
      return;
    }
    _stopPreviews();
    setState(() {
      _providerError = null;
      _selectedVoice =
          provider == TtsProviderKind.mimo &&
              !_voiceState.loading &&
              _voiceState.errorMessage == null
          ? _selectedVoice ?? _voiceState.selection
          : null;
      _step = _NewConversationStep.voice;
    });
  }

  void _advanceFromVoice() {
    final provider = _selectedProvider;
    if (provider == null) {
      return;
    }
    final ready = provider == TtsProviderKind.fish
        ? _fishConfigured
        : _mimoConfigured;
    if (!ready) {
      return;
    }
    _stopPreviews();
    setState(() {
      _providerError = null;
      _step = _NewConversationStep.mode;
    });
  }

  Future<void> _openVoiceLibrary() async {
    _stopPreviews();
    await context.push('/local-ai/voices');
    if (!mounted) {
      return;
    }
    await ref.read(voiceLibraryControllerProvider(_space).notifier).load();
    if (mounted && _selectedVoice == null) {
      setState(() => _selectedVoice = _voiceState.selection);
    }
  }

  Future<void> _retryVoiceLibrary() async {
    ref.invalidate(voiceLibraryControllerProvider(_space));
    await Future<void>.delayed(Duration.zero);
    if (!mounted) {
      return;
    }
    await Future.wait([
      ref.read(voiceLibraryControllerProvider(_space).notifier).load(),
      ref.read(mimoVoiceKeyControllerProvider(_space).notifier).load(),
    ]);
    ref.invalidate(cloudTtsConfigsProvider(_space));
  }

  Future<void> _openMimoSettings() async {
    _stopPreviews();
    await context.push('/local-ai/settings/voice?modality=tts');
    if (!mounted) {
      return;
    }
    await Future.wait([
      ref.read(voiceLibraryControllerProvider(_space).notifier).load(),
      ref.read(mimoVoiceKeyControllerProvider(_space).notifier).load(),
    ]);
    if (mounted) {
      setState(() => _providerError = null);
    }
  }

  Future<void> _openFishVoiceLibrary() async {
    _stopPreviews();
    final selectedId = await context.push<String>(
      '/local-ai/fish-voices?returnSelection=true',
    );
    if (!mounted) {
      return;
    }
    await ref.read(fishVoiceLibraryControllerProvider(_space).notifier).load();
    await ref.read(fishVoiceKeyControllerProvider(_space).notifier).load();
    if (!mounted) {
      return;
    }
    final voices = ref.read(fishVoiceLibraryControllerProvider(_space)).voices;
    final nextId =
        selectedId != null && voices.any((voice) => voice.id == selectedId)
        ? selectedId
        : _selectedFishVoiceId;
    final stillExists =
        nextId != null && voices.any((voice) => voice.id == nextId);
    setState(() {
      _selectedFishVoiceId = stillExists ? nextId : null;
      _providerError = null;
    });
  }

  Future<void> _openFishSettings() async {
    _stopPreviews();
    await context.push('/local-ai/settings/voice?modality=tts');
    if (!mounted) {
      return;
    }
    await Future.wait([
      ref.read(fishTtsSettingsControllerProvider(_space).notifier).load(),
      ref.read(fishVoiceLibraryControllerProvider(_space).notifier).load(),
      ref.read(fishVoiceKeyControllerProvider(_space).notifier).load(),
    ]);
    ref.invalidate(cloudTtsConfigsProvider(_space));
    if (mounted) {
      setState(() => _providerError = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = _roleState;
    final readiness = ref.watch(llmTextReadinessProvider(_space));
    ref.watch(cloudTtsConfigsProvider(_space));
    if (_selectedProvider != null && _selectedTtsConfigId == null) {
      final configs = _configsForProvider(_selectedProvider!);
      if (configs.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _selectedTtsConfigId == null) {
            setState(() => _selectedTtsConfigId = configs.first.id);
          }
        });
      }
    }
    // Keep auto-dispose flow controllers alive when moving between steps.
    ref.watch(localAiHomeControllerProvider(_space));
    ref.watch(fishTtsSettingsControllerProvider(_space));
    ref.watch(fishVoiceLibraryControllerProvider(_space));
    ref.watch(fishVoicePreviewControllerProvider(_space));
    ref.watch(mimoVoiceKeyControllerProvider(_space));
    ref.watch(fishVoiceKeyControllerProvider(_space));
    ref.watch(mimoVoiceAuditionControllerProvider(_space));
    ref.watch(voiceLibraryControllerProvider(_space));
    ref.listen<VoiceLibraryState>(voiceLibraryControllerProvider(_space), (
      previous,
      next,
    ) {
      if (!mounted ||
          _selectedProvider != TtsProviderKind.mimo ||
          _step != _NewConversationStep.voice ||
          next.loading ||
          next.errorMessage != null ||
          _selectedVoice != null) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedVoice == null) {
          setState(() => _selectedVoice = next.selection);
        }
      });
    });
    ref.listen<int>(appDataRevisionProvider, (previous, next) {
      if (previous == null || previous == next) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        ref
            .read(conversationRoleLibraryControllerProvider(_space).notifier)
            .load();
        ref.read(voiceLibraryControllerProvider(_space).notifier).load();
        ref.read(fishTtsSettingsControllerProvider(_space).notifier).load();
        ref.read(fishVoiceLibraryControllerProvider(_space).notifier).load();
        ref.read(mimoVoiceKeyControllerProvider(_space).notifier).load();
        ref.read(fishVoiceKeyControllerProvider(_space).notifier).load();
        ref.invalidate(cloudTtsConfigsProvider(_space));
      });
    });

    return Scaffold(
      backgroundColor: tokens.canvas,
      appBar: AppBar(title: const Text('新建对话')),
      body: SafeArea(child: _buildContent(state, tokens, readiness)),
    );
  }

  Widget _buildContent(
    ConversationRoleLibraryState state,
    AppTokens tokens,
    AsyncValue<LlmTextReadiness> readiness,
  ) {
    if (readiness.isLoading) {
      return const LoadingView(message: '正在加载数据…');
    }
    if (readiness.valueOrNull != LlmTextReadiness.ready) {
      return _ModelRequiredView(onOpenSettings: _openSettings);
    }
    return switch (_step) {
      _NewConversationStep.role when state.loading => const LoadingView(
        message: '正在加载数据…',
      ),
      _NewConversationStep.role
          when state.roles.isEmpty && state.errorMessage != null =>
        _LoadErrorView(
          message: state.errorMessage!,
          onRetry: () => ref
              .read(conversationRoleLibraryControllerProvider(_space).notifier)
              .load(),
        ),
      _NewConversationStep.role => _buildRoleStep(tokens),
      _NewConversationStep.provider => _buildProviderStep(tokens),
      _NewConversationStep.voice => _buildVoiceStep(tokens),
      _NewConversationStep.mode => _buildModeStep(tokens),
    };
  }

  Future<void> _openSettings() async {
    await context.push('/local-ai/settings');
    if (!mounted) {
      return;
    }
    ref.invalidate(llmTextReadinessProvider(_space));
  }

  Widget _buildProviderStep(AppTokens tokens) {
    return Column(
      children: [
        Expanded(
          child: RadioGroup<TtsProviderKind>(
            groupValue: _selectedProvider,
            onChanged: (provider) {
              if (provider != null) {
                _selectProvider(provider);
              }
            },
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                Text(
                  '选择语音服务',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: AppSpacing.md),
                _ProviderOptionCard(
                  key: const Key('new-conversation-provider-mimo'),
                  provider: TtsProviderKind.mimo,
                  title: 'MiMo',
                  selected: _selectedProvider == TtsProviderKind.mimo,
                  onSelect: () => _selectProvider(TtsProviderKind.mimo),
                ),
                const SizedBox(height: AppSpacing.sm),
                _ProviderOptionCard(
                  key: const Key('new-conversation-provider-fish'),
                  provider: TtsProviderKind.fish,
                  title: 'Fish Audio',
                  selected: _selectedProvider == TtsProviderKind.fish,
                  onSelect: () => _selectProvider(TtsProviderKind.fish),
                ),
                if (_selectedProvider case final provider?) ...[
                  const SizedBox(height: AppSpacing.lg),
                  DropdownButtonFormField<String>(
                    key: const Key('new-conversation-tts-config'),
                    initialValue: _selectedTtsConfigId,
                    decoration: const InputDecoration(labelText: '语音配置'),
                    items: [
                      for (final config in _configsForProvider(provider))
                        DropdownMenuItem(
                          value: config.id,
                          child: Text(
                            '${config.displayName} · ${config.modelName}',
                          ),
                        ),
                    ],
                    onChanged: (id) => setState(() {
                      _selectedTtsConfigId = id;
                      _providerError = null;
                    }),
                  ),
                  if (_configsForProvider(provider).isEmpty) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      '没有可用的语音配置，请先到 AI 服务设置中保存并启用。',
                      style: AppType.body.copyWith(color: tokens.redText),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    OutlinedButton.icon(
                      key: Key('new-conversation-${provider.name}-settings'),
                      onPressed: provider == TtsProviderKind.fish
                          ? _openFishSettings
                          : _openMimoSettings,
                      icon: const Icon(Icons.settings_outlined, size: 18),
                      label: const Text('去配置'),
                    ),
                  ],
                ],
                if (_providerError case final error?) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    error,
                    key: const Key('new-conversation-provider-error'),
                    style: AppType.body.copyWith(color: tokens.redText),
                  ),
                ],
              ],
            ),
          ),
        ),
        _StepActions(
          onBack: () => setState(() {
            _step = _NewConversationStep.role;
            _mode = null;
          }),
          nextEnabled: _selectedProvider != null,
          onNext: _advanceFromProvider,
        ),
      ],
    );
  }

  Widget _buildMimoVoiceContent(
    AppTokens tokens,
    VoiceLibraryState voiceState,
  ) {
    final mimoConfigured =
        _selectedTtsConfig?.adapterType == CloudAdapterType.mimoTts;
    final status = mimoConfigured
        ? null
        : VoiceStatusPanel(
            title: '缺少 MiMo 配置',
            message: '请选择一个可用的 MiMo 语音合成配置。',
            tone: VoiceStatusTone.warning,
            actionLabel: '去设置',
            actionKey: const Key('new-conversation-mimo-key-settings'),
            onAction: _openMimoSettings,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (status != null) ...[status, const SizedBox(height: AppSpacing.md)],
        if (voiceState.loading) ...[
          const LoadingHint(message: '正在加载声音…'),
          const SizedBox(height: AppSpacing.md),
        ] else if (voiceState.errorMessage != null) ...[
          VoiceStatusPanel(
            title: '读取 MiMo 声音失败',
            message: voiceState.errorMessage!,
            tone: VoiceStatusTone.error,
            actionLabel: '重试',
            actionKey: const Key('new-conversation-voice-retry'),
            onAction: _retryVoiceLibrary,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        RadioGroup<VoiceSelection>(
          groupValue: _selectedVoice,
          onChanged: (selection) {
            if (selection != null) {
              setState(() => _selectedVoice = selection);
            }
          },
          child: Column(
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '系统预设',
                  style: AppType.body.copyWith(
                    color: tokens.inkSoft,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final preset in systemVoicePresets) ...[
                VoiceOptionCard<VoiceSelection>(
                  key: Key(
                    'new-conversation-voice-preset-'
                    '${preset.providerVoiceId}',
                  ),
                  value: VoiceSelection.preset(preset.providerVoiceId),
                  title: preset.name,
                  sourceLabel: '${preset.gender} · ${preset.language}',
                  icon: Icons.record_voice_over_outlined,
                  selected:
                      _selectedVoice ==
                      VoiceSelection.preset(preset.providerVoiceId),
                  onTap: () => setState(
                    () => _selectedVoice = VoiceSelection.preset(
                      preset.providerVoiceId,
                    ),
                  ),
                  previewState: _mimoPreviewVisualState(
                    VoiceSelection.preset(preset.providerVoiceId),
                  ),
                  previewKey: Key(
                    'new-conversation-voice-preview-'
                    '${preset.providerVoiceId}',
                  ),
                  onPreview:
                      mimoConfigured &&
                          !_mimoAuditionState.previewing &&
                          !voiceState.loading
                      ? () => _previewMimoVoice(
                          VoiceSelection.preset(preset.providerVoiceId),
                        )
                      : null,
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              if (!voiceState.loading && voiceState.errorMessage == null) ...[
                const SizedBox(height: AppSpacing.md),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '我的声音',
                    style: AppType.body.copyWith(
                      color: tokens.inkSoft,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                if (voiceState.profiles.isEmpty)
                  const VoiceEmptyState(
                    title: '还没有自定义声音',
                    message: '使用页面上方的“管理声音”新建一个自定义声音。',
                  )
                else
                  for (final profile in voiceState.profiles) ...[
                    VoiceOptionCard<VoiceSelection>(
                      key: Key('new-conversation-voice-profile-${profile.id}'),
                      value: VoiceSelection.custom(profile.id),
                      title: profile.name,
                      sourceLabel: _voiceSourceLabel(profile),
                      icon: profile.sourceKind == VoiceSourceKind.clone
                          ? Icons.mic_none_outlined
                          : Icons.record_voice_over_outlined,
                      selected:
                          _selectedVoice == VoiceSelection.custom(profile.id),
                      onTap: () => setState(
                        () =>
                            _selectedVoice = VoiceSelection.custom(profile.id),
                      ),
                      previewState: _mimoPreviewVisualState(
                        VoiceSelection.custom(profile.id),
                      ),
                      previewKey: Key(
                        'new-conversation-voice-preview-${profile.id}',
                      ),
                      onPreview:
                          mimoConfigured && !_mimoAuditionState.previewing
                          ? () => _previewMimoVoice(
                              VoiceSelection.custom(profile.id),
                            )
                          : null,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
              ],
            ],
          ),
        ),
      ],
    );
  }

  VoicePreviewVisualState _mimoPreviewVisualState(VoiceSelection selection) {
    if (_mimoAuditionState.previewingSelection == selection) {
      return VoicePreviewVisualState.loading;
    }
    if (_mimoAuditionState.succeededSelection == selection) {
      return VoicePreviewVisualState.succeeded;
    }
    return VoicePreviewVisualState.idle;
  }

  Widget _buildFishVoiceContent(AppTokens tokens) {
    final voices = _fishVoiceState.voices;
    final previewState = _fishPreviewState;
    final error = _fishState.errorMessage ?? _fishVoiceState.errorMessage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_fishState.loading || _fishVoiceState.loading)
          const LoadingHint(message: '正在读取 Fish 配置…')
        else if (error != null) ...[
          VoiceStatusPanel(
            key: const Key('new-conversation-fish-error'),
            title: '读取 Fish 配置失败',
            message: error,
            tone: VoiceStatusTone.error,
            actionLabel: '重试',
            actionKey: const Key('new-conversation-fish-retry'),
            onAction: () async {
              await Future.wait([
                ref
                    .read(fishTtsSettingsControllerProvider(_space).notifier)
                    .load(),
                ref
                    .read(fishVoiceLibraryControllerProvider(_space).notifier)
                    .load(),
              ]);
            },
          ),
          const SizedBox(height: AppSpacing.md),
        ] else if (_selectedTtsConfig?.adapterType !=
            CloudAdapterType.fishTts) ...[
          VoiceStatusPanel(
            key: const Key('new-conversation-fish-not-configured'),
            title: '缺少 Fish 配置',
            message: _fishConfigurationMessage,
            tone: VoiceStatusTone.warning,
            actionLabel: '去配置',
            actionKey: const Key('new-conversation-fish-settings'),
            onAction: _openFishSettings,
          ),
          const SizedBox(height: AppSpacing.md),
        ] else ...[
          Text(
            '当前配置：${_selectedTtsConfig!.displayName} · '
            '${_selectedTtsConfig!.modelName}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (voices.isEmpty && !_fishState.loading && !_fishVoiceState.loading)
          const VoiceEmptyState(
            key: Key('new-conversation-fish-empty'),
            title: '还没有 Fish 声音',
            message: '先在 Fish 声音库添加并命名一个声音，再开始对话。',
          )
        else
          RadioGroup<FishVoice>(
            groupValue: _selectedFishVoice,
            onChanged: (voice) {
              if (voice != null) {
                setState(() {
                  _selectedFishVoiceId = voice.id;
                  _providerError = null;
                });
              }
            },
            child: Column(
              children: [
                for (final voice in voices) ...[
                  VoiceOptionCard<FishVoice>(
                    key: ValueKey('new-conversation-fish-voice-${voice.id}'),
                    value: voice,
                    title: voice.name,
                    sourceLabel:
                        'reference_id：${_shortReferenceId(voice.referenceId)}',
                    icon: Icons.graphic_eq,
                    selected: _selectedFishVoice == voice,
                    onTap: () => setState(() {
                      _selectedFishVoiceId = voice.id;
                      _providerError = null;
                    }),
                    previewState:
                        previewState.previewingReferenceId == voice.referenceId
                        ? VoicePreviewVisualState.loading
                        : previewState.succeededReferenceId == voice.referenceId
                        ? VoicePreviewVisualState.succeeded
                        : VoicePreviewVisualState.idle,
                    previewKey: ValueKey(
                      'new-conversation-fish-preview-${voice.id}',
                    ),
                    onPreview:
                        _selectedTtsConfig?.adapterType !=
                                CloudAdapterType.fishTts ||
                            previewState.previewing
                        ? null
                        : () => _previewFishVoice(voice),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
              ],
            ),
          ),
      ],
    );
  }

  String _shortReferenceId(String value) {
    if (value.length <= 20) {
      return value;
    }
    return '${value.substring(0, 10)}…${value.substring(value.length - 6)}';
  }

  Widget _buildRoleStep(AppTokens tokens) {
    final selectedId = _selectedId;
    return Column(
      children: [
        Expanded(
          child: RadioGroup<String>(
            groupValue: selectedId,
            onChanged: (roleId) => setState(() => _selectedRoleId = roleId),
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: const Key('new-conversation-role-manage'),
                    onPressed: _openRoleManagement,
                    icon: const Icon(Icons.manage_accounts_outlined),
                    label: const Text('管理角色'),
                  ),
                ),
                Text(
                  '这次和谁聊？',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: AppSpacing.md),
                for (final role in _entries) ...[
                  _RoleOptionCard(
                    key: Key('new-conversation-role-${role.id}'),
                    role: role,
                    selected: role.id == selectedId,
                    onSelect: () => setState(() => _selectedRoleId = role.id),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
              ],
            ),
          ),
        ),
        _StepActions(
          onBack: null,
          nextEnabled: selectedId != null,
          onNext: _advanceFromRole,
        ),
      ],
    );
  }

  Widget _buildVoiceStep(AppTokens tokens) {
    final provider = _selectedProvider;
    final fish = provider == TtsProviderKind.fish;
    final voiceState = _voiceState;
    final nextEnabled = fish ? _fishConfigured : _mimoConfigured;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择声音',
                      style: AppType.headline.copyWith(color: tokens.ink),
                    ),
                  ),
                  TextButton.icon(
                    key: fish
                        ? const Key('new-conversation-fish-manage')
                        : const Key('new-conversation-voice-manage'),
                    onPressed: fish ? _openFishVoiceLibrary : _openVoiceLibrary,
                    icon: const Icon(Icons.library_music_outlined),
                    label: const Text('管理声音'),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                '试听会消耗服务额度，仅在点击试听时请求。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              if (fish)
                _buildFishVoiceContent(tokens)
              else
                _buildMimoVoiceContent(tokens, voiceState),
            ],
          ),
        ),
        _StepActions(
          onBack: () {
            _stopPreviews();
            setState(() {
              _step = _NewConversationStep.provider;
              _mode = null;
            });
          },
          nextEnabled: nextEnabled,
          onNext: _advanceFromVoice,
        ),
      ],
    );
  }

  String _voiceSourceLabel(VoiceProfile profile) {
    return switch (profile.sourceKind) {
      VoiceSourceKind.presetCopy => '预设音色',
      VoiceSourceKind.design => '文字设计',
      VoiceSourceKind.clone => '声音克隆',
    };
  }

  Widget _buildModeStep(AppTokens tokens) {
    final designingScene = ref
        .watch(localAiHomeControllerProvider(_space))
        .designingScene;
    final structured = _mode == _ChatModeChoice.structured;
    final busy = designingScene || _startingStructured || _creatingGeneral;
    final fishReady =
        _selectedProvider != TtsProviderKind.fish || _fishConfigured;
    return Column(
      children: [
        Expanded(
          child: IgnorePointer(
            ignoring: busy,
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                Text(
                  '选择聊天方式',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                if (_selectedProvider == TtsProviderKind.fish &&
                    !_fishConfigured) ...[
                  const SizedBox(height: AppSpacing.md),
                  _buildFishVoiceContent(tokens),
                ],
                if (_providerError case final error?) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    error,
                    key: const Key('new-conversation-provider-error'),
                    style: AppType.body.copyWith(color: tokens.redText),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                _ModeOptionCard(
                  key: const Key('new-conversation-mode-general'),
                  title: '普通聊天',
                  subtitle: _selectedProvider == TtsProviderKind.fish
                      ? 'Fish 语音 · 自由交流'
                      : '角色 · 自由交流',
                  selected: _mode == _ChatModeChoice.general,
                  onSelect: () =>
                      setState(() => _mode = _ChatModeChoice.general),
                ),
                const SizedBox(height: AppSpacing.sm),
                _ModeOptionCard(
                  key: const Key('new-conversation-mode-structured'),
                  title: '结构化聊天',
                  subtitle: '场景 · 结构化练习',
                  selected: structured,
                  onSelect: () =>
                      setState(() => _mode = _ChatModeChoice.structured),
                ),
                if (structured) ...[
                  const SizedBox(height: AppSpacing.lg),
                  if (designingScene) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      '正在设计场景…',
                      style: AppType.body.copyWith(color: tokens.inkSoft),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  Text(
                    '设置结构化对话',
                    style: AppType.headline.copyWith(color: tokens.ink),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  // The form keeps its own draft state, so a failed design
                  // attempt never loses the user's selections.
                  StructuredChatForm(
                    key: const Key('structured-chat-form'),
                    controller: _structuredFormController,
                    showSubmitButton: false,
                    onStart: _createStructured,
                  ),
                ],
              ],
            ),
          ),
        ),
        _StepActions(
          onBack: busy
              ? null
              : () {
                  _stopPreviews();
                  setState(() {
                    _step = _NewConversationStep.voice;
                    _mode = null;
                  });
                },
          nextKey: const Key('new-conversation-start-chat'),
          nextLabel: '开始聊天',
          nextEnabled:
              !busy &&
              fishReady &&
              (_mode == _ChatModeChoice.general ||
                  (structured && _structuredFormController.canStart)),
          onNext: switch (_mode) {
            _ChatModeChoice.general => () {
              _createGeneral();
            },
            _ChatModeChoice.structured => _structuredFormController.submit,
            null => null,
          },
        ),
      ],
    );
  }
}

class _ProviderOptionCard extends StatelessWidget {
  const _ProviderOptionCard({
    super.key,
    required this.provider,
    required this.title,
    required this.selected,
    required this.onSelect,
  });

  final TtsProviderKind provider;
  final String title;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      backgroundColor: selected ? tokens.primary.withValues(alpha: 0.08) : null,
      borderColor: selected ? tokens.primary : null,
      padding: EdgeInsets.zero,
      child: ListTile(
        onTap: onSelect,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        leading: Icon(
          provider == TtsProviderKind.mimo
              ? Icons.record_voice_over_outlined
              : Icons.graphic_eq,
          color: selected ? tokens.primary : tokens.inkSoft,
        ),
        title: Text(title),
        trailing: Radio<TtsProviderKind>(
          key: Key('new-conversation-provider-radio-${provider.name}'),
          value: provider,
        ),
      ),
    );
  }
}

class _RoleOptionCard extends StatelessWidget {
  const _RoleOptionCard({
    super.key,
    required this.role,
    required this.selected,
    required this.onSelect,
  });

  final ConversationRole role;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      backgroundColor: selected ? tokens.primary.withValues(alpha: 0.08) : null,
      borderColor: selected ? tokens.primary : null,
      padding: EdgeInsets.zero,
      child: ListTile(
        onTap: onSelect,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        title: Text(role.name),
        trailing: Radio<String>(
          key: Key('new-conversation-role-radio-${role.id}'),
          value: role.id,
        ),
      ),
    );
  }
}

class _ModeOptionCard extends StatelessWidget {
  const _ModeOptionCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onSelect,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      backgroundColor: selected ? tokens.primary.withValues(alpha: 0.08) : null,
      borderColor: selected ? tokens.primary : null,
      padding: EdgeInsets.zero,
      child: ListTile(
        onTap: onSelect,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: selected
            ? Icon(Icons.check_circle, color: tokens.primary)
            : const Icon(Icons.radio_button_unchecked),
      ),
    );
  }
}

class _StepActions extends StatelessWidget {
  const _StepActions({
    required this.onBack,
    required this.nextEnabled,
    required this.onNext,
    this.nextKey = const Key('new-conversation-next'),
    this.nextLabel = '下一步',
  });

  final VoidCallback? onBack;
  final bool nextEnabled;
  final VoidCallback? onNext;
  final Key nextKey;
  final String nextLabel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: Row(
        children: [
          if (onBack != null)
            TextButton(onPressed: onBack, child: const Text('上一步')),
          const Spacer(),
          FilledButton(
            key: nextKey,
            onPressed: nextEnabled ? onNext : null,
            child: Text(nextLabel),
          ),
        ],
      ),
    );
  }
}

class _ModelRequiredView extends StatelessWidget {
  const _ModelRequiredView({required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: AppCard(
          key: const Key('new-conversation-model-required'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '请先配置文本模型',
                style: AppType.headline.copyWith(color: tokens.ink),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '配置文本模型和 Key 后，才能创建新的对话。',
                style: AppType.body.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              FilledButton.icon(
                key: const Key('new-conversation-open-settings'),
                onPressed: onOpenSettings,
                icon: const Icon(Icons.tune_outlined),
                label: const Text('去设置'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LoadErrorView extends StatelessWidget {
  const _LoadErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(message, style: AppType.body.copyWith(color: tokens.redText)),
            const SizedBox(height: AppSpacing.md),
            OutlinedButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
