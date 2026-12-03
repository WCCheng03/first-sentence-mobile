import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../../../core/theme.dart';
import '../application/conversation_role_library_controller.dart';
import '../application/fish_tts_settings_controller.dart';
import '../application/local_ai_home_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/conversation_role.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import 'widgets/structured_chat_form.dart';
import 'widgets/voice_summary_card.dart' show voiceSourceLabel;

/// How the user wants to talk after picking a role.
enum _ChatModeChoice { general, structured }

enum _NewConversationStep { provider, role, mode }

/// Provider-first creation flow: pick MiMo or Fish, then a role only for MiMo,
/// then a mode. General chat starts immediately; structured chat expands its
/// form inline.
class NewConversationScreen extends ConsumerStatefulWidget {
  const NewConversationScreen({super.key, this.space});

  final SpaceId? space;

  @override
  ConsumerState<NewConversationScreen> createState() =>
      _NewConversationScreenState();
}

class _NewConversationScreenState extends ConsumerState<NewConversationScreen> {
  static const String _fishConfigurationMessage =
      '请先保存 Fish Audio API Key、reference_id 和模型';

  late final SpaceId _space;
  late final StructuredChatFormController _structuredFormController;
  _NewConversationStep _step = _NewConversationStep.provider;
  TtsProviderKind? _selectedProvider;
  String? _selectedRoleId;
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
        ref.read(fishTtsSettingsControllerProvider(_space).notifier).load();
      }
    });
  }

  ConversationRoleLibraryState get _roleState =>
      ref.watch(conversationRoleLibraryControllerProvider(_space));

  FishTtsSettingsState get _fishState =>
      ref.watch(fishTtsSettingsControllerProvider(_space));

  bool get _fishConfigured =>
      !_fishState.loading &&
      !_fishState.busy &&
      _fishState.keyConfigured &&
      _fishState.referenceId.trim().isNotEmpty;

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
        referenceId: _fishState.referenceId.trim(),
      ),
      TtsProviderKind.fish || null => null,
    };
  }

  List<ConversationRole> get _entries {
    final state = _roleState;
    final defaultRole = state.defaultRole;
    return <ConversationRole>[
      if (defaultRole != null) defaultRole,
      ...state.roles.where((role) => role.id != defaultRole?.id),
    ];
  }

  Future<void> _createGeneral() async {
    final executionContext = _executionContext;
    if (_creatingGeneral || executionContext == null) {
      if (executionContext == null && mounted) {
        setState(() => _providerError = _fishConfigurationMessage);
      }
      return;
    }
    setState(() => _creatingGeneral = true);
    try {
      final id = await ref
          .read(localAiHomeControllerProvider(_space).notifier)
          .createGeneralChat(
            ttsContext: executionContext,
            roleId: _selectedProvider == TtsProviderKind.mimo
                ? _selectedId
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

  Future<void> _createStructured(StructuredChatDraft draft) async {
    final ttsContext = _executionContext;
    if (ttsContext == null) {
      if (mounted) {
        setState(() => _providerError = _fishConfigurationMessage);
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
            roleId: _selectedProvider == TtsProviderKind.mimo
                ? _selectedId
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
      _selectedRoleId = null;
      _mode = null;
      _providerError = null;
    });
  }

  void _advanceFromProvider() {
    final provider = _selectedProvider;
    if (provider == null) {
      return;
    }
    setState(() {
      _providerError = null;
      _step = provider == TtsProviderKind.mimo
          ? _NewConversationStep.role
          : _NewConversationStep.mode;
    });
  }

  Future<void> _openFishSettings() async {
    await context.push('/local-ai/settings');
    if (!mounted) {
      return;
    }
    await ref.read(fishTtsSettingsControllerProvider(_space).notifier).load();
    if (mounted) {
      setState(() => _providerError = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = _roleState;
    final readiness = ref.watch(llmTextReadinessProvider(_space));
    // Keep the auto-dispose Fish settings controller alive while the flow is
    // open, including the initial provider step before Fish is selected.
    ref.watch(fishTtsSettingsControllerProvider(_space));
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
      _NewConversationStep.provider => _buildProviderStep(tokens),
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
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '每个新对话会固定使用这里选择的服务。',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
                const SizedBox(height: AppSpacing.md),
                _ProviderOptionCard(
                  key: const Key('new-conversation-provider-mimo'),
                  provider: TtsProviderKind.mimo,
                  title: 'MiMo',
                  subtitle: '使用对话角色和 MiMo 语音。',
                  selected: _selectedProvider == TtsProviderKind.mimo,
                  onSelect: () => _selectProvider(TtsProviderKind.mimo),
                ),
                const SizedBox(height: AppSpacing.sm),
                _ProviderOptionCard(
                  key: const Key('new-conversation-provider-fish'),
                  provider: TtsProviderKind.fish,
                  title: 'Fish Audio',
                  subtitle: '使用已保存的 Fish 声音，不使用对话角色。',
                  selected: _selectedProvider == TtsProviderKind.fish,
                  onSelect: () => _selectProvider(TtsProviderKind.fish),
                ),
                if (_selectedProvider == TtsProviderKind.fish) ...[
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
              ],
            ),
          ),
        ),
        _StepActions(
          onBack: null,
          nextEnabled: _selectedProvider != null,
          onNext: _advanceFromProvider,
        ),
      ],
    );
  }

  Widget _buildFishConfiguration(AppTokens tokens) {
    if (_fishState.loading) {
      return AppCard(
        key: const Key('new-conversation-fish-loading'),
        child: Text(
          '正在读取 Fish 配置…',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
      );
    }
    if (_fishConfigured) {
      return AppCard(
        key: const Key('new-conversation-fish-configured'),
        spineColor: tokens.green,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Fish 配置已就绪',
              style: AppType.body.copyWith(
                color: tokens.ink,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${_fishState.model.label} · ${_fishState.referenceId}',
              style: AppType.body.copyWith(color: tokens.inkSoft),
            ),
          ],
        ),
      );
    }
    return AppCard(
      key: const Key('new-conversation-fish-not-configured'),
      spineColor: tokens.amber,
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
                    onPressed: () =>
                        context.push('/local-ai/conversation-roles'),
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
                    isDefault: role.id == _roleState.defaultRole?.id,
                    onSelect: () => setState(() => _selectedRoleId = role.id),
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
          nextEnabled: selectedId != null,
          onNext: () => setState(() {
            _step = _NewConversationStep.mode;
          }),
        ),
      ],
    );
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
                  subtitle: '和选定的角色自由聊。',
                  selected: _mode == _ChatModeChoice.general,
                  onSelect: () =>
                      setState(() => _mode = _ChatModeChoice.general),
                ),
                const SizedBox(height: AppSpacing.sm),
                _ModeOptionCard(
                  key: const Key('new-conversation-mode-structured'),
                  title: '结构化聊天',
                  subtitle: '选语言、场景和话题，由 AI 设计对话场景。',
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
                  _step = _selectedProvider == TtsProviderKind.mimo
                      ? _NewConversationStep.role
                      : _NewConversationStep.provider;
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
    required this.isDefault,
    required this.onSelect,
  });

  final ConversationRole role;
  final bool selected;
  final bool isDefault;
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
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              voiceSourceLabel(role.sourceKind),
              key: Key('new-conversation-role-source-${role.id}'),
            ),
            if (isDefault) const Text('默认角色'),
          ],
        ),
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
