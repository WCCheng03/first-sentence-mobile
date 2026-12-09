import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../application/llm_settings_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import 'widgets/llm_profile_editor_sheet.dart';

/// Kept for old deep links. Voice links are redirected by the router.
enum LlmSettingsTab {
  roles,
  text,
  voice;

  static LlmSettingsTab fromQuery(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'voice' => voice,
      'roles' => roles,
      _ => text,
    };
  }
}

/// Text-model settings. ASR and TTS live in their own modality screens.
class LlmProviderSettingsScreen extends ConsumerStatefulWidget {
  const LlmProviderSettingsScreen({
    super.key,
    this.space,
    this.initialTab = LlmSettingsTab.text,
  });

  static const String route = '/local-ai/settings';
  static const String voiceRoute = '$route?tab=voice';

  final SpaceId? space;
  final LlmSettingsTab initialTab;

  @override
  ConsumerState<LlmProviderSettingsScreen> createState() =>
      _LlmProviderSettingsScreenState();
}

class _LlmProviderSettingsScreenState
    extends ConsumerState<LlmProviderSettingsScreen> {
  late final SpaceId _space;
  bool _editorOpen = false;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(llmSettingsControllerProvider(_space).notifier).load();
      }
    });
  }

  LlmSettingsController get _controller =>
      ref.read(llmSettingsControllerProvider(_space).notifier);

  Future<void> _openEditor([LlmProfile? profile]) async {
    setState(() => _editorOpen = true);
    try {
      await LlmProfileEditorSheet.show(
        context,
        space: _space,
        profile: profile,
      );
    } finally {
      if (mounted) setState(() => _editorOpen = false);
    }
  }

  Future<void> _clearKey(LlmProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清除 API Key？'),
        content: Text('“${profile.displayName}”将保留，但下一次需要鉴权的请求会提示补齐凭证。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(dialogContext),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _controller.clearProfileApiKey(profile.id);
    }
  }

  Future<void> _remove(LlmProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(profile.isArchived ? '归档配置？' : '删除配置？'),
        content: Text(
          profile.isArchived
              ? '配置仍会被历史对话或造句练习引用，因此会保留为归档。'
              : '没有历史引用时会永久删除；有历史引用时会改为归档。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(dialogContext),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(profile.isArchived ? '归档' : '删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _controller.deleteProfile(profile.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(llmSettingsControllerProvider(_space));
    final busy = state.loading || state.busy;
    final status = _editorOpen ? null : llmStatusLine(state);
    return Scaffold(
      appBar: AppBar(title: const Text('文本模型')),
      body: SafeArea(
        child: Column(
          children: [
            if (status != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  0,
                ),
                child: LlmStatusBanner(
                  message: status.message,
                  isError: status.isError,
                ),
              ),
            Expanded(
              child: state.loading
                  ? const LoadingView(message: '正在加载文本模型…')
                  : _buildList(context, state, busy),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context, LlmSettingsState state, bool busy) {
    final tokens = context.tokens;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '文本模型',
                style: AppType.headline.copyWith(color: tokens.ink),
              ),
            ),
            TextButton.icon(
              key: const Key('settings-text-add'),
              onPressed: busy ? null : () => _openEditor(),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('添加模型'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '影响新对话、造句练习和学习材料生成；已有会话继续使用自己的模型快照。',
          style: AppType.body.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.md),
        if (state.activeProfileId == null) ...[
          _NoActiveProfileCard(hasProfiles: state.profiles.isNotEmpty),
          const SizedBox(height: AppSpacing.md),
        ],
        for (final profile in state.profiles)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: _ProfileCard(
              profile: profile,
              isActive: profile.id == state.activeProfileId,
              busy: busy,
              onSetCurrent: () => _controller.selectProfile(profile.id),
              onEdit: () => _openEditor(profile),
              onClearKey: () => _clearKey(profile),
              onDelete: () => _remove(profile),
            ),
          ),
      ],
    );
  }
}

class _NoActiveProfileCard extends StatelessWidget {
  const _NoActiveProfileCard({required this.hasProfiles});

  final bool hasProfiles;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('未选择模型', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            hasProfiles
                ? '当前没有可用的文本模型。请选择一个配置；在选好之前文本 AI 会停用，不会自动切换到其他配置。'
                : '还没有文本模型配置。添加并启用后，对话、造句和学习材料生成才会使用云端文本 AI。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
        ],
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.profile,
    required this.isActive,
    required this.busy,
    required this.onSetCurrent,
    required this.onEdit,
    required this.onClearKey,
    required this.onDelete,
  });

  final LlmProfile profile;
  final bool isActive;
  final bool busy;
  final VoidCallback onSetCurrent;
  final VoidCallback onEdit;
  final VoidCallback onClearKey;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final stateLabel = profile.isArchived
        ? '已归档'
        : !profile.isReady
        ? '草稿'
        : isActive
        ? '当前'
        : '可用';
    return AppCard(
      key: Key('llm-profile-${profile.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  profile.displayName,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
              Text(
                stateLabel,
                style: AppType.caption.copyWith(
                  color: isActive ? tokens.primaryText : tokens.inkSoft,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${profile.protocol.wire} · ${profile.modelId}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            profile.baseUrl,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              if (!isActive && !profile.isArchived && profile.isReady)
                FilledButton(
                  key: Key('llm-set-current-${profile.id}'),
                  onPressed: busy ? null : onSetCurrent,
                  child: const Text('设为当前'),
                ),
              OutlinedButton(
                key: Key('llm-edit-${profile.id}'),
                onPressed: busy ? null : onEdit,
                child: const Text('编辑'),
              ),
              TextButton(
                key: Key('llm-profile-clear-key-${profile.id}'),
                onPressed: busy ? null : onClearKey,
                child: const Text('清除 Key'),
              ),
              TextButton(
                key: Key('llm-profile-delete-${profile.id}'),
                onPressed: busy ? null : onDelete,
                child: Text(profile.isArchived ? '归档' : '删除'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
