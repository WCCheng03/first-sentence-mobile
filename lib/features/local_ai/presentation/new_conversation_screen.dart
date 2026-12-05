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
import '../application/voice_library_controller.dart';
import '../data/local_voice_repository.dart';
import '../domain/conversation_role.dart';
import '../domain/fish_voice.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import '../domain/voice_preset_catalog.dart';
import 'llm_provider_settings_screen.dart';
import 'widgets/structured_chat_form.dart';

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

class _NewConversationScreenState extends ConsumerState<NewConversationScreen> {
  static const String _fishConfigurationMessage =
      '请先保存 Fish Audio API Key，并选择一个 Fish 声音';

  late final SpaceId _space;
  late final StructuredChatFormController _structuredFormController;
  _NewConversationStep _step = _NewConversationStep.role;
  TtsProviderKind? _selectedProvider;
  String? _selectedRoleId;
  VoiceSelection? _selectedVoice;
  String? _selectedFishVoiceId;
  _ChatModeChoice? _mode;
  bool _creatingGeneral = false;
  bool _startingStructured = false;
  String? _providerError;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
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

  bool get _fishConfigured =>
      !_fishState.loading &&
      !_fishState.busy &&
      !_fishVoiceState.loading &&
      _fishState.keyConfigured &&
      _selectedFishVoice != null;

  void _onStructuredFormChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _structuredFormController
      ..removeListener(_onStructuredFormChanged)
      ..dispose();
    super.dispose();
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
    return switch (_selectedProvider) {
      TtsProviderKind.mimo => const TtsExecutionContext.mimo(),
      TtsProviderKind.fish when _fishConfigured => TtsExecutionContext.fish(
        model: _fishState.model,
        referenceId: _selectedFishVoice!.referenceId,
      ),
      TtsProviderKind.fish || null => null,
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

  void _selectProvider(TtsProviderKind provider) {
    if (_selectedProvider == provider) {
      return;
    }
    setState(() {
      _selectedProvider = provider;
      _selectedVoice = null;
      _selectedFishVoiceId = null;
      _mode = null;
      _providerError = null;
    });
  }

  Future<void> _previewFishVoice(FishVoice voice) async {
    await ref
        .read(fishVoicePreviewControllerProvider(_space).notifier)
        .preview(voice.referenceId);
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
    if (provider == null) {
      return;
    }
    setState(() {
      _providerError = null;
      _selectedVoice = provider == TtsProviderKind.mimo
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
        : _selectedVoice != null;
    if (!ready) {
      return;
    }
    setState(() {
      _providerError = null;
      _step = _NewConversationStep.mode;
    });
  }

  Future<void> _openVoiceLibrary() async {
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
    await ref.read(voiceLibraryControllerProvider(_space).notifier).load();
  }

  Future<void> _openFishVoiceLibrary() async {
    final selectedId = await context.push<String>(
      '/local-ai/fish-voices?returnSelection=true',
    );
    if (!mounted) {
      return;
    }
    await ref.read(fishVoiceLibraryControllerProvider(_space).notifier).load();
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
    await context.push(LlmProviderSettingsScreen.voiceRoute);
    if (!mounted) {
      return;
    }
    await Future.wait([
      ref.read(fishTtsSettingsControllerProvider(_space).notifier).load(),
      ref.read(fishVoiceLibraryControllerProvider(_space).notifier).load(),
    ]);
    if (mounted) {
      setState(() => _providerError = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = _roleState;
    final readiness = ref.watch(llmTextReadinessProvider(_space));
    // Keep auto-dispose flow controllers alive when moving between steps.
    ref.watch(localAiHomeControllerProvider(_space));
    ref.watch(fishTtsSettingsControllerProvider(_space));
    ref.watch(fishVoiceLibraryControllerProvider(_space));
    ref.watch(fishVoicePreviewControllerProvider(_space));
    ref.watch(voiceLibraryControllerProvider(_space));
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
    final voiceState = _voiceState;
    final voiceReady =
        _selectedProvider != TtsProviderKind.mimo ||
        (!voiceState.loading && voiceState.errorMessage == null);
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
                  subtitle: 'MiMo 语音',
                  selected: _selectedProvider == TtsProviderKind.mimo,
                  onSelect: () => _selectProvider(TtsProviderKind.mimo),
                ),
                const SizedBox(height: AppSpacing.sm),
                _ProviderOptionCard(
                  key: const Key('new-conversation-provider-fish'),
                  provider: TtsProviderKind.fish,
                  title: 'Fish Audio',
                  subtitle: 'Fish 参考音频',
                  selected: _selectedProvider == TtsProviderKind.fish,
                  onSelect: () => _selectProvider(TtsProviderKind.fish),
                ),
                if (_selectedProvider == TtsProviderKind.mimo &&
                    voiceState.loading) ...[
                  const SizedBox(height: AppSpacing.md),
                  const LinearProgressIndicator(),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '正在读取默认声音…',
                    style: AppType.body.copyWith(color: tokens.inkSoft),
                  ),
                ],
                if (_selectedProvider == TtsProviderKind.mimo &&
                    voiceState.errorMessage != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    voiceState.errorMessage!,
                    style: AppType.body.copyWith(color: tokens.redText),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton(
                    key: const Key('new-conversation-voice-retry'),
                    onPressed: _retryVoiceLibrary,
                    child: const Text('重试'),
                  ),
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
          nextEnabled: _selectedProvider != null && voiceReady,
          onNext: _advanceFromProvider,
        ),
      ],
    );
  }

  Widget _buildFishConfiguration(AppTokens tokens) {
    if (_fishState.loading || _fishVoiceState.loading) {
      return AppCard(
        key: const Key('new-conversation-fish-loading'),
        child: Text(
          '正在读取 Fish 配置…',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
      );
    }

    final error = _fishState.errorMessage ?? _fishVoiceState.errorMessage;
    if (error != null) {
      return AppCard(
        key: const Key('new-conversation-fish-error'),
        borderColor: tokens.red,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(error, style: AppType.body.copyWith(color: tokens.redText)),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              key: const Key('new-conversation-fish-retry'),
              onPressed: () async {
                await Future.wait([
                  ref
                      .read(fishTtsSettingsControllerProvider(_space).notifier)
                      .load(),
                  ref
                      .read(fishVoiceLibraryControllerProvider(_space).notifier)
                      .load(),
                ]);
              },
              icon: const Icon(Icons.refresh),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }

    if (!_fishState.keyConfigured) {
      return AppCard(
        key: const Key('new-conversation-fish-not-configured'),
        borderColor: tokens.amber,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Fish 尚未配置完整',
              style: AppType.body.copyWith(
                color: tokens.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              _fishConfigurationMessage,
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              key: const Key('new-conversation-fish-settings'),
              onPressed: _openFishSettings,
              icon: const Icon(Icons.tune_outlined),
              label: const Text('去配置 Fish'),
            ),
          ],
        ),
      );
    }

    final voices = _fishVoiceState.voices;
    final previewState = _fishPreviewState;
    if (voices.isEmpty) {
      return AppCard(
        key: const Key('new-conversation-fish-not-configured'),
        borderColor: tokens.amber,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '还没有 Fish 声音',
              style: AppType.body.copyWith(
                color: tokens.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '先在 Fish 声音库添加并命名一个声音，再开始对话。',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.sm),
            OutlinedButton.icon(
              key: const Key('new-conversation-fish-manage'),
              onPressed: _openFishVoiceLibrary,
              icon: const Icon(Icons.add),
              label: const Text('添加 Fish 声音'),
            ),
          ],
        ),
      );
    }

    return AppCard(
      key: const Key('new-conversation-fish-configured'),
      borderColor: _selectedFishVoice == null ? tokens.amber : tokens.green,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '选择 Fish 声音',
            style: AppType.body.copyWith(
              color: tokens.ink,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '全局模型：${_fishState.model.label}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.sm),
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
                for (final voice in voices)
                  RadioListTile<FishVoice>(
                    key: ValueKey('new-conversation-fish-voice-${voice.id}'),
                    value: voice,
                    contentPadding: EdgeInsets.zero,
                    title: Text(voice.name),
                    subtitle: Text(
                      voice.referenceId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    secondary: IconButton(
                      key: ValueKey(
                        'new-conversation-fish-preview-${voice.id}',
                      ),
                      onPressed:
                          !_fishState.keyConfigured || previewState.previewing
                          ? null
                          : () => _previewFishVoice(voice),
                      tooltip: '试听',
                      icon:
                          previewState.previewingReferenceId ==
                              voice.referenceId
                          ? const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow_rounded),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              OutlinedButton.icon(
                key: const Key('new-conversation-fish-manage'),
                onPressed: _openFishVoiceLibrary,
                icon: const Icon(Icons.library_music_outlined, size: 18),
                label: const Text('管理 Fish 声音'),
              ),
              TextButton.icon(
                key: const Key('new-conversation-fish-settings'),
                onPressed: _openFishSettings,
                icon: const Icon(Icons.tune_outlined, size: 18),
                label: const Text('Fish 设置'),
              ),
            ],
          ),
        ],
      ),
    );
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
    final nextEnabled = fish
        ? _fishConfigured
        : _selectedVoice != null &&
              !voiceState.loading &&
              voiceState.errorMessage == null;
    return Column(
      children: [
        Expanded(
          child: fish
              ? ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    Text(
                      '选择声音',
                      style: AppType.headline.copyWith(color: tokens.ink),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    _buildFishConfiguration(tokens),
                  ],
                )
              : voiceState.loading
              ? const LoadingView(message: '正在加载声音…')
              : voiceState.errorMessage != null
              ? _LoadErrorView(
                  message: voiceState.errorMessage!,
                  onRetry: _retryVoiceLibrary,
                )
              : RadioGroup<VoiceSelection>(
                  groupValue: _selectedVoice,
                  onChanged: (selection) {
                    if (selection != null) {
                      setState(() => _selectedVoice = selection);
                    }
                  },
                  child: ListView(
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '选择声音',
                              style: AppType.headline.copyWith(
                                color: tokens.ink,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            key: const Key('new-conversation-voice-manage'),
                            onPressed: _openVoiceLibrary,
                            icon: const Icon(Icons.library_music_outlined),
                            label: const Text('管理声音'),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        '系统预设',
                        style: AppType.body.copyWith(
                          color: tokens.inkSoft,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      for (final preset in systemVoicePresets) ...[
                        _VoiceOptionCard(
                          key: Key(
                            'new-conversation-voice-preset-'
                            '${preset.providerVoiceId}',
                          ),
                          title: preset.name,
                          subtitle: '${preset.gender} · ${preset.language}',
                          value: VoiceSelection.preset(preset.providerVoiceId),
                          groupValue: _selectedVoice,
                          onSelect: () => setState(
                            () => _selectedVoice = VoiceSelection.preset(
                              preset.providerVoiceId,
                            ),
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                      ],
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        '我的声音',
                        style: AppType.body.copyWith(
                          color: tokens.inkSoft,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      if (voiceState.profiles.isEmpty)
                        AppCard(
                          muted: true,
                          child: Text(
                            '还没有自定义声音。',
                            style: AppType.body.copyWith(color: tokens.inkSoft),
                          ),
                        )
                      else
                        for (final profile in voiceState.profiles) ...[
                          _VoiceOptionCard(
                            key: Key(
                              'new-conversation-voice-profile-${profile.id}',
                            ),
                            title: profile.name,
                            subtitle: _voiceSourceLabel(profile),
                            value: VoiceSelection.custom(profile.id),
                            groupValue: _selectedVoice,
                            onSelect: () => setState(
                              () => _selectedVoice = VoiceSelection.custom(
                                profile.id,
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                        ],
                    ],
                  ),
                ),
        ),
        _StepActions(
          onBack: () => setState(() {
            _step = _NewConversationStep.provider;
            _mode = null;
          }),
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
                  _buildFishConfiguration(tokens),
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
              : () => setState(() {
                  _step = _NewConversationStep.voice;
                  _mode = null;
                }),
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
    required this.subtitle,
    required this.selected,
    required this.onSelect,
  });

  final TtsProviderKind provider;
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
        leading: Icon(
          provider == TtsProviderKind.mimo
              ? Icons.record_voice_over_outlined
              : Icons.graphic_eq,
          color: selected ? tokens.primary : tokens.inkSoft,
        ),
        title: Text(title),
        subtitle: Text(subtitle),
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
        leading: CircleAvatar(child: Text(_initial(role.name))),
        title: Text('${role.name} · ${role.tagline}'),
        trailing: Radio<String>(
          key: Key('new-conversation-role-radio-${role.id}'),
          value: role.id,
        ),
      ),
    );
  }

  String _initial(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      return '角';
    }
    return String.fromCharCode(trimmed.runes.first);
  }
}

class _VoiceOptionCard extends StatelessWidget {
  const _VoiceOptionCard({
    super.key,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.groupValue,
    required this.onSelect,
  });

  final String title;
  final String subtitle;
  final VoiceSelection value;
  final VoiceSelection? groupValue;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final selected = value == groupValue;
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
          value.kind == VoiceSelectionKind.preset
              ? Icons.record_voice_over_outlined
              : Icons.mic_none_outlined,
          color: selected ? tokens.primary : tokens.inkSoft,
        ),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: Radio<VoiceSelection>(value: value),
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
          spineColor: tokens.amber,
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
