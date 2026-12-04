import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../application/local_ai_providers.dart';
import '../application/voice_library_controller.dart';
import '../application/voice_profile_editor_controller.dart';
import '../data/local_voice_repository.dart';
import '../domain/local_ai_models.dart';
import '../domain/space_id.dart';
import '../domain/voice_preset_catalog.dart';
import 'llm_provider_settings_screen.dart';
import 'voice_profile_editor_screen.dart';

/// Independent MiMo voice library.
class VoiceLibraryScreen extends ConsumerStatefulWidget {
  const VoiceLibraryScreen({super.key, this.space});

  static const String route = '/local-ai/voices';

  final SpaceId? space;

  @override
  ConsumerState<VoiceLibraryScreen> createState() => _VoiceLibraryScreenState();
}

class _VoiceLibraryScreenState extends ConsumerState<VoiceLibraryScreen> {
  late final SpaceId _space;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _controller.load();
      }
    });
  }

  VoiceLibraryController get _controller =>
      ref.read(voiceLibraryControllerProvider(_space).notifier);

  Future<void> _openEditor({String? profileId}) async {
    final uri = Uri(
      path: VoiceProfileEditorScreen.route,
      queryParameters: profileId == null ? null : {'profileId': profileId},
    );
    await context.push(uri.toString());
    if (mounted) {
      await _controller.load();
    }
  }

  Future<void> _setDefault(VoiceSelection selection) async {
    await _controller.setDefault(selection);
    if (!mounted) {
      return;
    }
    final error = ref.read(voiceLibraryControllerProvider(_space)).errorMessage;
    if (error != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(error)));
    }
  }

  Future<void> _confirmDelete(VoiceProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除声音？'),
        content: Text('将删除“${profile.name}”及其未被使用的克隆样本。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _controller.deleteProfile(profile.id);
  }

  Future<void> _preview(VoiceProfile profile) async {
    final editor = ref.read(
      voiceProfileEditorControllerProvider(_space).notifier,
    );
    editor.startEdit(profile);
    final result = await editor.preview();
    if (!mounted || result == VoicePreviewResult.stale) {
      return;
    }
    final previewState = ref.read(voiceProfileEditorControllerProvider(_space));
    final messenger = ScaffoldMessenger.of(context);
    switch (result) {
      case VoicePreviewResult.success:
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('试听已生成')));
        return;
      case VoicePreviewResult.failure:
        final error = previewState.previewError;
        if (error == null) {
          return;
        }
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(error),
              action: previewState.previewNeedsSettings
                  ? SnackBarAction(
                      label: '前往设置',
                      onPressed: () =>
                          context.push(LlmProviderSettingsScreen.voiceRoute),
                    )
                  : null,
            ),
          );
        return;
      case VoicePreviewResult.stale:
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = voiceLibraryControllerProvider(_space);
    final state = ref.watch(provider);
    final editorState = ref.watch(voiceProfileEditorControllerProvider(_space));
    ref.listen<int>(appDataRevisionProvider, (previous, next) {
      if (previous == null || previous == next) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _controller.load();
        }
      });
    });
    ref.listen<VoiceLibraryState>(provider, (previous, next) {
      final error = next.errorMessage;
      if (error != null &&
          error != previous?.errorMessage &&
          next.profiles.isNotEmpty &&
          mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(error)));
      }
    });

    return Scaffold(
      appBar: AppBar(title: const Text('声音库')),
      body: SafeArea(
        child: state.loading
            ? const LoadingView(message: '正在加载数据…')
            : state.profiles.isEmpty && state.errorMessage != null
            ? _LoadErrorView(
                message: state.errorMessage!,
                onRetry: _controller.load,
              )
            : ListView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  FilledButton.icon(
                    key: const Key('voice-library-create'),
                    onPressed: () => _openEditor(),
                    icon: const Icon(Icons.add),
                    label: const Text('新建声音'),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  const SectionHeader(title: '系统预设'),
                  const SizedBox(height: AppSpacing.sm),
                  for (final preset in systemVoicePresets) ...[
                    _PresetTile(
                      preset: preset,
                      selected:
                          state.selection.kind == VoiceSelectionKind.preset &&
                          state.selection.presetVoiceId ==
                              preset.providerVoiceId,
                      onTap: () => _setDefault(
                        VoiceSelection.preset(preset.providerVoiceId),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  const SectionHeader(title: '我的声音'),
                  const SizedBox(height: AppSpacing.sm),
                  if (state.profiles.isEmpty)
                    AppCard(
                      muted: true,
                      child: Text(
                        '还没有自定义声音。',
                        style: AppType.body.copyWith(
                          color: context.tokens.inkSoft,
                        ),
                      ),
                    )
                  else
                    for (final profile in state.profiles) ...[
                      _ProfileCard(
                        profile: profile,
                        selected:
                            state.selection.kind == VoiceSelectionKind.custom &&
                            state.selection.profileId == profile.id,
                        onDefault: () =>
                            _setDefault(VoiceSelection.custom(profile.id)),
                        previewing:
                            editorState.previewing &&
                            editorState.draft.profileId == profile.id,
                        onPreview: () => _preview(profile),
                        onEdit: () => _openEditor(profileId: profile.id),
                        onDelete: () => _confirmDelete(profile),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                    ],
                ],
              ),
      ),
    );
  }
}

class _PresetTile extends StatelessWidget {
  const _PresetTile({
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final SystemVoicePreset preset;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      padding: EdgeInsets.zero,
      borderColor: selected ? tokens.primary : null,
      backgroundColor: selected ? tokens.primary.withValues(alpha: 0.08) : null,
      child: ListTile(
        key: Key('voice-preset-${preset.providerVoiceId}'),
        onTap: onTap,
        leading: Icon(
          selected ? Icons.check_circle : Icons.radio_button_unchecked,
          key: selected
              ? Key('voice-preset-active-${preset.providerVoiceId}')
              : null,
          color: selected ? tokens.primary : tokens.inkSoft,
        ),
        title: Text(preset.name),
        subtitle: Text(preset.gender),
        trailing: selected
            ? Text(
                '默认',
                style: AppType.caption.copyWith(color: tokens.primaryText),
              )
            : null,
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.profile,
    required this.selected,
    required this.onDefault,
    required this.previewing,
    required this.onPreview,
    required this.onEdit,
    required this.onDelete,
  });

  final VoiceProfile profile;
  final bool selected;
  final VoidCallback onDefault;
  final bool previewing;
  final VoidCallback onPreview;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      key: Key('voice-profile-card-${profile.id}'),
      borderColor: selected ? tokens.primary : null,
      spineColor: selected ? tokens.primary : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      style: AppType.headline.copyWith(color: tokens.ink),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      _sourceLabel(profile),
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    ),
                  ],
                ),
              ),
              if (selected)
                Padding(
                  key: Key('voice-profile-default-active-${profile.id}'),
                  padding: const EdgeInsets.only(left: AppSpacing.sm),
                  child: Icon(
                    Icons.check_circle,
                    size: 20,
                    color: tokens.primary,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            _styleSummary(profile.style),
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              if (selected)
                TextButton.icon(
                  onPressed: null,
                  icon: const Icon(Icons.star, size: 18),
                  label: const Text('默认声音'),
                )
              else
                TextButton.icon(
                  key: Key('voice-profile-default-${profile.id}'),
                  onPressed: onDefault,
                  icon: const Icon(Icons.star_border, size: 18),
                  label: const Text('设为默认'),
                ),
              TextButton.icon(
                key: Key('voice-profile-preview-${profile.id}'),
                onPressed: previewing ? null : onPreview,
                icon: previewing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.volume_up_outlined, size: 18),
                label: Text(previewing ? '生成中…' : '试听'),
              ),
              TextButton.icon(
                key: Key('voice-profile-edit-${profile.id}'),
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('编辑'),
              ),
              TextButton.icon(
                key: Key('voice-profile-delete-${profile.id}'),
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('删除'),
              ),
            ],
          ),
        ],
      ),
    );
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

class _LoadErrorView extends StatelessWidget {
  const _LoadErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              style: AppType.body.copyWith(color: context.tokens.redText),
            ),
            const SizedBox(height: AppSpacing.md),
            OutlinedButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
