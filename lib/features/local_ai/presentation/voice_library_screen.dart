import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/theme.dart';

import '../../../core/ui/state_views.dart';
import '../application/local_ai_providers.dart';
import '../application/mimo_voice_audition_controller.dart';
import '../application/voice_key_controller.dart';
import '../application/voice_library_controller.dart';
import '../data/local_voice_repository.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/voice_preset_catalog.dart';
import 'llm_provider_settings_screen.dart';
import 'voice_profile_editor_screen.dart';
import 'widgets/voice_cards.dart';
import 'widgets/voice_feedback.dart';

/// Independent MiMo voice library.
class VoiceLibraryScreen extends ConsumerStatefulWidget {
  const VoiceLibraryScreen({super.key, this.space});

  static const String route = '/local-ai/voices';

  final SpaceId? space;

  @override
  ConsumerState<VoiceLibraryScreen> createState() => _VoiceLibraryScreenState();
}

class _VoiceLibraryScreenState extends ConsumerState<VoiceLibraryScreen>
    with WidgetsBindingObserver {
  late final SpaceId _space;
  late final MimoVoiceAuditionController _auditionController;
  bool _mutating = false;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    _auditionController = ref.read(
      mimoVoiceAuditionControllerProvider(_space).notifier,
    );
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _refreshAll();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void deactivate() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_auditionController.stop());
    });
    super.deactivate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _stopAudition();
    }
  }

  VoiceLibraryController get _controller =>
      ref.read(voiceLibraryControllerProvider(_space).notifier);

  MimoVoiceAuditionController get _audition =>
      ref.read(mimoVoiceAuditionControllerProvider(_space).notifier);

  VoiceKeyController get _keyController =>
      ref.read(mimoVoiceKeyControllerProvider(_space).notifier);

  Future<void> _refreshAll() async {
    await Future.wait([_controller.load(), _keyController.load()]);
  }

  Future<void> _stopAudition() async {
    await _audition.stop();
  }

  Future<void> _openEditor({String? profileId}) async {
    if (_mutating) {
      return;
    }
    await _stopAudition();
    if (!mounted) {
      return;
    }
    final uri = Uri(
      path: VoiceProfileEditorScreen.route,
      queryParameters: profileId == null ? null : {'profileId': profileId},
    );
    await context.push(uri.toString());
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _openProviderSettings() async {
    await _stopAudition();
    if (!mounted) {
      return;
    }
    await context.push(LlmProviderSettingsScreen.voiceRoute);
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _setDefault(VoiceSelection selection) async {
    if (_mutating) {
      return;
    }
    setState(() => _mutating = true);
    try {
      await _controller.setDefault(selection);
      if (!mounted) {
        return;
      }
      final error = ref
          .read(voiceLibraryControllerProvider(_space))
          .errorMessage;
      if (error != null) {
        _showSnackBar(error);
      }
    } finally {
      if (mounted) {
        setState(() => _mutating = false);
      }
    }
  }

  Future<void> _confirmDelete(VoiceProfile profile) async {
    if (_mutating) {
      return;
    }
    await _stopAudition();
    if (!mounted) {
      return;
    }
    final selection = ref
        .read(voiceLibraryControllerProvider(_space))
        .selection;
    final isDefault =
        selection.kind == VoiceSelectionKind.custom &&
        selection.profileId == profile.id;
    final confirmed = await showVoiceDeleteConfirmation(
      context,
      body:
          '将删除“${profile.name}”及其未被使用的克隆样本。'
          '${isDefault ? '删除后当前默认声音会回退到系统默认声音。' : ''}',
      busy: _mutating,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _mutating = true);
    try {
      await _controller.deleteProfile(profile.id);
      if (mounted) {
        final error = ref
            .read(voiceLibraryControllerProvider(_space))
            .errorMessage;
        if (error != null) {
          _showSnackBar(error);
        }
      }
    } finally {
      if (mounted) {
        setState(() => _mutating = false);
      }
    }
  }

  Future<void> _preview(VoiceSelection selection) async {
    await _audition.preview(selection);
    if (!mounted) {
      return;
    }
    final error = ref
        .read(mimoVoiceAuditionControllerProvider(_space))
        .errorMessage;
    if (error != null) {
      _showSnackBar(error);
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final provider = voiceLibraryControllerProvider(_space);
    final state = ref.watch(provider);
    final keyState = ref.watch(mimoVoiceKeyControllerProvider(_space));
    final auditionState = ref.watch(
      mimoVoiceAuditionControllerProvider(_space),
    );
    ref.listen<int>(appDataRevisionProvider, (previous, next) {
      if (previous == null || previous == next) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _refreshAll();
        }
      });
    });
    ref.listen<VoiceLibraryState>(provider, (previous, next) {
      final error = next.errorMessage;
      if (error != null &&
          error != previous?.errorMessage &&
          next.profiles.isNotEmpty &&
          mounted) {
        _showSnackBar(error);
      }
    });

    if (state.loading ||
        keyState.availability == VoiceKeyAvailability.loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('声音库')),
        body: const SafeArea(child: LoadingView(message: '正在加载数据…')),
      );
    }
    if (state.profiles.isEmpty && state.errorMessage != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('声音库')),
        body: SafeArea(
          child: ErrorView(message: state.errorMessage!, onRetry: _refreshAll),
        ),
      );
    }

    final busy = _mutating || keyState.busy;
    return Scaffold(
      appBar: AppBar(title: const Text('声音库')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            FilledButton.icon(
              key: const Key('voice-library-create'),
              onPressed: busy ? null : () => _openEditor(),
              icon: const Icon(Icons.add),
              label: const Text('新建声音'),
            ),
            if (_statusPanel(keyState) case final panel?) ...[
              const SizedBox(height: AppSpacing.md),
              panel,
            ],
            if (state.errorMessage != null && state.profiles.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.md),
              VoiceStatusPanel(
                title: '刷新声音库失败',
                message: state.errorMessage!,
                tone: VoiceStatusTone.error,
                actionLabel: '重试',
                onAction: _refreshAll,
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Text(
              '试听会消耗服务额度，仅在点击试听时请求。',
              style: AppType.caption.copyWith(color: context.tokens.inkSoft),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '系统预设',
              style: AppType.headline.copyWith(color: context.tokens.ink),
            ),
            const SizedBox(height: AppSpacing.sm),
            for (final preset in systemVoicePresets) ...[
              _presetCard(preset, state, keyState, auditionState, busy),
              const SizedBox(height: AppSpacing.sm),
            ],
            const SizedBox(height: AppSpacing.md),
            Text(
              '我的声音',
              style: AppType.headline.copyWith(color: context.tokens.ink),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (state.profiles.isEmpty)
              const VoiceEmptyState(
                title: '还没有自定义声音',
                message: '使用页面顶部的“新建声音”添加一个自定义声音。',
              )
            else
              for (final profile in state.profiles) ...[
                _profileCard(profile, state, keyState, auditionState, busy),
                const SizedBox(height: AppSpacing.sm),
              ],
          ],
        ),
      ),
    );
  }

  Widget? _statusPanel(VoiceKeyState keyState) {
    return switch (keyState.availability) {
      VoiceKeyAvailability.unreadable => VoiceStatusPanel(
        title: '无法读取 MiMo Key',
        message: keyState.errorMessage ?? '请稍后重试。',
        tone: VoiceStatusTone.error,
        actionLabel: '重试',
        actionKey: const Key('mimo-key-retry'),
        onAction: _refreshAll,
      ),
      VoiceKeyAvailability.missing => VoiceStatusPanel(
        title: '缺少 MiMo Key',
        message: '保存 Key 后才能试听 MiMo 声音。',
        tone: VoiceStatusTone.warning,
        actionLabel: '去设置',
        actionKey: const Key('mimo-key-settings'),
        onAction: _openProviderSettings,
      ),
      VoiceKeyAvailability.loading || VoiceKeyAvailability.ready => null,
    };
  }

  Widget _presetCard(
    SystemVoicePreset preset,
    VoiceLibraryState state,
    VoiceKeyState keyState,
    MimoVoiceAuditionState auditionState,
    bool busy,
  ) {
    final selection = VoiceSelection.preset(preset.providerVoiceId);
    final selected = state.selection == selection;
    final preview = _previewVisualState(selection, auditionState);
    return VoiceManagementCard(
      key: Key('voice-preset-${preset.providerVoiceId}'),
      title: preset.name,
      sourceLabel: '${preset.gender} · ${preset.language}',
      icon: Icons.record_voice_over_outlined,
      statusLabel: selected ? '默认' : null,
      busy: busy,
      previewState: preview,
      previewKey: Key('voice-preset-preview-${preset.providerVoiceId}'),
      menuKey: Key('voice-preset-more-${preset.providerVoiceId}'),
      onPreview: _previewEnabled(keyState, auditionState)
          ? () => _preview(selection)
          : null,
      menuActions: selected
          ? const []
          : [
              VoiceMenuAction(
                id: 'default-${preset.providerVoiceId}',
                label: '设为默认',
                icon: Icons.star_border,
                onSelected: () => _setDefault(selection),
              ),
            ],
    );
  }

  Widget _profileCard(
    VoiceProfile profile,
    VoiceLibraryState state,
    VoiceKeyState keyState,
    MimoVoiceAuditionState auditionState,
    bool busy,
  ) {
    final selection = VoiceSelection.custom(profile.id);
    final selected = state.selection == selection;
    final preview = _previewVisualState(selection, auditionState);
    return VoiceManagementCard(
      key: Key('voice-profile-card-${profile.id}'),
      title: profile.name,
      sourceLabel: _sourceLabel(profile),
      summary: _styleSummary(profile.style),
      statusLabel: selected ? '默认' : null,
      icon: profile.sourceKind == VoiceSourceKind.clone
          ? Icons.mic_none_outlined
          : Icons.record_voice_over_outlined,
      busy: busy,
      previewState: preview,
      previewKey: Key('voice-profile-preview-${profile.id}'),
      editKey: Key('voice-profile-edit-${profile.id}'),
      menuKey: Key('voice-profile-more-${profile.id}'),
      onPreview: _previewEnabled(keyState, auditionState)
          ? () => _preview(selection)
          : null,
      onEdit: () => _openEditor(profileId: profile.id),
      menuActions: [
        if (!selected)
          VoiceMenuAction(
            id: 'default-${profile.id}',
            label: '设为默认',
            icon: Icons.star_border,
            onSelected: () => _setDefault(selection),
          ),
        VoiceMenuAction(
          id: 'delete-${profile.id}',
          label: '删除',
          icon: Icons.delete_outline,
          destructive: true,
          onSelected: () => _confirmDelete(profile),
        ),
      ],
    );
  }

  VoicePreviewVisualState _previewVisualState(
    VoiceSelection selection,
    MimoVoiceAuditionState state,
  ) {
    if (state.previewingSelection == selection) {
      return VoicePreviewVisualState.loading;
    }
    if (state.succeededSelection == selection) {
      return VoicePreviewVisualState.succeeded;
    }
    return VoicePreviewVisualState.idle;
  }

  bool _previewEnabled(
    VoiceKeyState keyState,
    MimoVoiceAuditionState auditionState,
  ) {
    return !auditionState.previewing && !_mutating;
  }

  String _sourceLabel(VoiceProfile profile) {
    return switch (profile.sourceKind) {
      VoiceSourceKind.presetCopy =>
        '预设音色 · ${_presetName(profile.presetVoiceId)}',
      VoiceSourceKind.design => '文字设计',
      VoiceSourceKind.clone => '声音克隆',
    };
  }

  String _presetName(String? id) {
    for (final preset in systemVoicePresets) {
      if (preset.providerVoiceId == id) {
        return preset.name;
      }
    }
    return '系统预设';
  }

  String _styleSummary(VoiceStyle style) {
    final parts = <String>[
      '语速 ${style.pace.label}',
      '播放 ${style.playbackRate}x',
      if (style.emotion.trim().isNotEmpty) '情绪 ${style.emotion.trim()}',
      if (style.accent.trim().isNotEmpty) '口音 ${style.accent.trim()}',
      if (style.role.trim().isNotEmpty) '角色 ${style.role.trim()}',
    ];
    return parts.join(' · ');
  }
}
