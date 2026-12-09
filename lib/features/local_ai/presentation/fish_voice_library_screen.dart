import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/state/app_data_change.dart';
import '../../../core/theme.dart';

import '../../../core/ui/state_views.dart';
import '../application/fish_voice_preview_controller.dart';
import '../application/fish_voice_library_controller.dart';
import '../application/local_ai_providers.dart';
import '../application/voice_key_controller.dart';
import '../domain/fish_voice.dart';
import '../domain/space_id.dart';
import 'llm_provider_settings_screen.dart';
import 'widgets/fish_voice_editor_sheet.dart';
import 'widgets/voice_cards.dart';
import 'widgets/voice_feedback.dart';

/// Manages named Fish Audio reference voices for one local space.
class FishVoiceLibraryScreen extends ConsumerStatefulWidget {
  const FishVoiceLibraryScreen({
    super.key,
    this.space,
    this.returnSelection = false,
  });

  static const String route = '/local-ai/fish-voices';

  final SpaceId? space;
  final bool returnSelection;

  @override
  ConsumerState<FishVoiceLibraryScreen> createState() =>
      _FishVoiceLibraryScreenState();
}

class _FishVoiceLibraryScreenState extends ConsumerState<FishVoiceLibraryScreen>
    with WidgetsBindingObserver {
  late final SpaceId _space;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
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
    final preview = ref.read(
      fishVoicePreviewControllerProvider(_space).notifier,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(preview.stop());
    });
    super.deactivate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _stopPreview();
    }
  }

  FishVoiceLibraryController get _controller =>
      ref.read(fishVoiceLibraryControllerProvider(_space).notifier);

  VoiceKeyController get _keyController =>
      ref.read(fishVoiceKeyControllerProvider(_space).notifier);

  Future<void> _refreshAll() async {
    await Future.wait([_controller.load(), _keyController.load()]);
  }

  void _stopPreview() {
    unawaited(
      ref.read(fishVoicePreviewControllerProvider(_space).notifier).stop(),
    );
  }

  Future<void> _openEditor({FishVoice? voice}) async {
    final adding = voice == null;
    _stopPreview();
    final result = await FishVoiceEditorSheet.show(
      context,
      space: _space,
      voice: voice,
    );
    if (!mounted || result == null) {
      return;
    }
    if (adding && widget.returnSelection) {
      Navigator.of(context).pop(result.id);
    }
  }

  Future<void> _openProviderSettings() async {
    _stopPreview();
    await context.push(LlmProviderSettingsScreen.voiceRoute);
    if (mounted) {
      await _refreshAll();
    }
  }

  Future<void> _confirmDelete(FishVoice voice) async {
    _stopPreview();
    final libraryState = ref.read(fishVoiceLibraryControllerProvider(_space));
    final confirmed = await showVoiceDeleteConfirmation(
      context,
      body:
          '将永久删除“${voice.name}”。已有对话仍会保留原来的声音和名称。'
          '如需继续使用，只能重新添加。',
      busy: libraryState.busy,
    );
    if (!confirmed || !mounted) {
      return;
    }
    await _controller.delete(voice.id);
    if (mounted) {
      final error = ref
          .read(fishVoiceLibraryControllerProvider(_space))
          .errorMessage;
      if (error != null) {
        _showSnackBar(error);
      }
    }
  }

  Future<void> _preview(FishVoice voice) async {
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
      _showSnackBar(error);
    }
  }

  Future<void> _copyReferenceId(FishVoice voice) async {
    await Clipboard.setData(ClipboardData(text: voice.referenceId));
    if (mounted) {
      _showSnackBar('已复制 reference ID');
    }
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final libraryProvider = fishVoiceLibraryControllerProvider(_space);
    final previewProvider = fishVoicePreviewControllerProvider(_space);
    final libraryState = ref.watch(libraryProvider);
    final previewState = ref.watch(previewProvider);
    final keyState = ref.watch(fishVoiceKeyControllerProvider(_space));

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
    ref.listen<FishVoiceLibraryState>(libraryProvider, (previous, next) {
      final error = next.errorMessage;
      if (error != null &&
          error != previous?.errorMessage &&
          next.voices.isNotEmpty &&
          mounted) {
        _showSnackBar(error);
      }
    });

    if (libraryState.loading) {
      return Scaffold(
        appBar: AppBar(title: const Text('Fish 声音')),
        body: const SafeArea(child: LoadingView(message: '正在读取 Fish 声音库…')),
      );
    }
    if (libraryState.voices.isEmpty && libraryState.errorMessage != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Fish 声音')),
        body: SafeArea(
          child: ErrorView(
            message: libraryState.errorMessage!,
            onRetry: _refreshAll,
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Fish 声音')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            FilledButton.icon(
              key: const Key('fish-voice-library-create'),
              onPressed: libraryState.busy ? null : () => _openEditor(),
              icon: const Icon(Icons.add),
              label: const Text('新建声音'),
            ),
            if (_statusPanel(keyState) case final panel?) ...[
              const SizedBox(height: AppSpacing.md),
              panel,
            ],
            if (libraryState.errorMessage != null &&
                libraryState.voices.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.md),
              VoiceStatusPanel(
                title: '刷新 Fish 声音库失败',
                message: libraryState.errorMessage!,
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
              '我的声音',
              style: AppType.headline.copyWith(color: context.tokens.ink),
            ),
            const SizedBox(height: AppSpacing.sm),
            if (libraryState.voices.isEmpty)
              const VoiceEmptyState(
                title: '还没有 Fish 声音',
                message: '保存常用的 reference_id，并给每个声音一个容易辨认的名称。',
              )
            else
              for (final voice in libraryState.voices) ...[
                _voiceCard(voice, previewState, keyState, libraryState.busy),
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
        title: '无法读取 Fish Key',
        message: keyState.errorMessage ?? '请稍后重试。',
        tone: VoiceStatusTone.error,
        actionLabel: '重试',
        actionKey: const Key('fish-key-retry'),
        onAction: _refreshAll,
      ),
      VoiceKeyAvailability.missing => VoiceStatusPanel(
        title: '缺少 Fish Key',
        message: '保存 Key 后才能试听 Fish 声音。',
        tone: VoiceStatusTone.warning,
        actionLabel: '去设置',
        actionKey: const Key('fish-key-settings'),
        onAction: _openProviderSettings,
      ),
      VoiceKeyAvailability.loading || VoiceKeyAvailability.ready => null,
    };
  }

  Widget _voiceCard(
    FishVoice voice,
    FishVoicePreviewState previewState,
    VoiceKeyState keyState,
    bool busy,
  ) {
    final previewing = previewState.previewingReferenceId == voice.referenceId;
    final previewSucceeded =
        !previewState.previewing &&
        previewState.succeededReferenceId == voice.referenceId;
    final previewEnabled = keyState.usable && !previewState.previewing && !busy;

    return VoiceManagementCard(
      key: Key('fish-voice-card-${voice.id}'),
      title: voice.name,
      sourceLabel: 'reference_id：${_shortReferenceId(voice.referenceId)}',
      icon: Icons.graphic_eq,
      busy: busy,
      previewState: previewing
          ? VoicePreviewVisualState.loading
          : previewSucceeded
          ? VoicePreviewVisualState.succeeded
          : VoicePreviewVisualState.idle,
      previewKey: Key('fish-voice-preview-${voice.id}'),
      editKey: Key('fish-voice-edit-${voice.id}'),
      menuKey: Key('fish-voice-more-${voice.id}'),
      onPreview: previewEnabled ? () => _preview(voice) : null,
      onEdit: () => _openEditor(voice: voice),
      menuActions: [
        VoiceMenuAction(
          id: 'copy-${voice.id}',
          label: '复制 ID',
          icon: Icons.content_copy_outlined,
          onSelected: () => _copyReferenceId(voice),
        ),
        VoiceMenuAction(
          id: 'delete-${voice.id}',
          label: '删除',
          icon: Icons.delete_outline,
          destructive: true,
          onSelected: () => _confirmDelete(voice),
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
}
