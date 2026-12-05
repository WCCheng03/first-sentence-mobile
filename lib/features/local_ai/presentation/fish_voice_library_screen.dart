import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../application/fish_voice_library_controller.dart';
import '../application/fish_voice_preview_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/fish_voice.dart';
import '../domain/space_id.dart';
import 'widgets/fish_voice_editor_sheet.dart';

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

class _FishVoiceLibraryScreenState
    extends ConsumerState<FishVoiceLibraryScreen> {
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

  FishVoiceLibraryController get _controller =>
      ref.read(fishVoiceLibraryControllerProvider(_space).notifier);

  FishVoicePreviewController get _previewController =>
      ref.read(fishVoicePreviewControllerProvider(_space).notifier);

  Future<void> _openEditor({FishVoice? voice}) async {
    final adding = voice == null;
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

  Future<void> _confirmDelete(FishVoice voice) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('永久删除声音？'),
        content: Text(
          '将永久删除“${voice.name}”。已有对话仍会保留原来的声音和名称。'
          '如需继续使用，只能重新添加。',
        ),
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
    await _previewController.preview(voice.referenceId);
    if (!mounted) {
      return;
    }
    final previewState = ref.read(fishVoicePreviewControllerProvider(_space));
    final error = previewState.errorMessage;
    if (error != null) {
      _showSnackBar(error);
    }
  }

  Future<void> _copyReferenceId(FishVoice voice) async {
    await Clipboard.setData(ClipboardData(text: voice.referenceId));
    if (!mounted) {
      return;
    }
    _showSnackBar('已复制 reference ID');
  }

  void _showSnackBar(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final libraryState = ref.watch(fishVoiceLibraryControllerProvider(_space));
    final previewState = ref.watch(fishVoicePreviewControllerProvider(_space));

    return Scaffold(
      appBar: AppBar(title: const Text('Fish 声音')),
      body: SafeArea(
        child: libraryState.loading
            ? const LoadingView(message: '正在读取 Fish 声音库…')
            : libraryState.voices.isEmpty && libraryState.errorMessage != null
            ? _LoadErrorView(
                message: libraryState.errorMessage!,
                onRetry: _controller.load,
              )
            : ListView(
                padding: const EdgeInsets.all(AppSpacing.lg),
                children: [
                  FilledButton.icon(
                    key: const Key('fish-voice-library-create'),
                    onPressed: () => _openEditor(),
                    icon: const Icon(Icons.add),
                    label: const Text('添加 Fish 声音'),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppCard(
                    muted: true,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 20,
                          color: tokens.inkSoft,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '试听会消耗 Fish Audio 额度，仅在点击试听时请求。',
                            style: AppType.body.copyWith(color: tokens.inkSoft),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!libraryState.keyConfigured) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      '未配置 Fish Audio API Key，试听不可用；仍可添加、重命名和删除声音。',
                      style: AppType.caption.copyWith(color: tokens.inkSoft),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  if (libraryState.voices.isEmpty)
                    AppCard(
                      muted: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '还没有 Fish 声音',
                            style: AppType.headline.copyWith(color: tokens.ink),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            '保存常用的 reference_id，并给每个声音一个容易辨认的名称。',
                            style: AppType.body.copyWith(color: tokens.inkSoft),
                          ),
                        ],
                      ),
                    )
                  else
                    for (final voice in libraryState.voices) ...[
                      _FishVoiceCard(
                        key: Key('fish-voice-card-${voice.id}'),
                        voice: voice,
                        keyConfigured: libraryState.keyConfigured,
                        previewState: previewState,
                        onPreview: () => _preview(voice),
                        onCopy: () => _copyReferenceId(voice),
                        onRename: () => _openEditor(voice: voice),
                        onDelete: () => _confirmDelete(voice),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                    ],
                ],
              ),
      ),
    );
  }
}

class _FishVoiceCard extends StatelessWidget {
  const _FishVoiceCard({
    super.key,
    required this.voice,
    required this.keyConfigured,
    required this.previewState,
    required this.onPreview,
    required this.onCopy,
    required this.onRename,
    required this.onDelete,
  });

  final FishVoice voice;
  final bool keyConfigured;
  final FishVoicePreviewState previewState;
  final VoidCallback onPreview;
  final VoidCallback onCopy;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final previewing = previewState.previewingReferenceId == voice.referenceId;
    final previewSucceeded =
        !previewState.previewing &&
        previewState.succeededReferenceId == voice.referenceId;
    final previewEnabled = keyConfigured && !previewState.previewing;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(voice.name, style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          SelectableText(
            'reference_id：${_shortReferenceId(voice.referenceId)}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              TextButton.icon(
                key: Key('fish-voice-preview-${voice.id}'),
                onPressed: previewEnabled ? onPreview : null,
                icon: previewing
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        previewSucceeded
                            ? Icons.check_circle_outline
                            : Icons.volume_up_outlined,
                        size: 18,
                      ),
                label: Text(
                  previewing
                      ? '试听中…'
                      : previewSucceeded
                      ? '再次试听'
                      : '试听',
                ),
              ),
              TextButton.icon(
                key: Key('fish-voice-copy-${voice.id}'),
                onPressed: onCopy,
                icon: const Icon(Icons.content_copy_outlined, size: 18),
                label: const Text('复制 ID'),
              ),
              TextButton.icon(
                key: Key('fish-voice-rename-${voice.id}'),
                onPressed: onRename,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('重命名'),
              ),
              TextButton.icon(
                key: Key('fish-voice-delete-${voice.id}'),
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
}

String _shortReferenceId(String value) {
  if (value.length <= 20) {
    return value;
  }
  return '${value.substring(0, 10)}…${value.substring(value.length - 6)}';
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
