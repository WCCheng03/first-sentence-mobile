import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme.dart';
import '../../application/local_ai_providers.dart';
import '../../application/voice_key_controller.dart';
import '../../domain/fish_voice.dart';
import '../../domain/space_id.dart';

/// Bottom-sheet editor for adding or renaming a Fish reference voice.
///
/// A reference id can only be entered while adding. Existing voices expose the
/// id as read-only because changing it would silently change the voice behind
/// historical conversations.
class FishVoiceEditorSheet extends ConsumerStatefulWidget {
  const FishVoiceEditorSheet({super.key, required this.space, this.voice});

  final SpaceId space;
  final FishVoice? voice;

  static Future<FishVoice?> show(
    BuildContext context, {
    required SpaceId space,
    FishVoice? voice,
  }) {
    return showModalBottomSheet<FishVoice>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => FishVoiceEditorSheet(space: space, voice: voice),
    );
  }

  @override
  ConsumerState<FishVoiceEditorSheet> createState() =>
      _FishVoiceEditorSheetState();
}

class _FishVoiceEditorSheetState extends ConsumerState<FishVoiceEditorSheet> {
  late final TextEditingController _name;
  late final TextEditingController _referenceId;

  bool get _editing => widget.voice != null;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.voice?.name ?? '');
    _referenceId = TextEditingController(text: widget.voice?.referenceId ?? '');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      ref
          .read(fishVoiceLibraryControllerProvider(widget.space).notifier)
          .clearError();
      ref
          .read(fishVoicePreviewControllerProvider(widget.space).notifier)
          .clear();
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _referenceId.dispose();
    super.dispose();
  }

  @override
  void deactivate() {
    final preview = ref.read(
      fishVoicePreviewControllerProvider(widget.space).notifier,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(preview.stop());
    });
    super.deactivate();
  }

  Future<void> _preview() async {
    final referenceId = _referenceId.text.trim();
    await ref
        .read(fishVoicePreviewControllerProvider(widget.space).notifier)
        .preview(referenceId);
  }

  Future<void> _save() async {
    final library = ref.read(
      fishVoiceLibraryControllerProvider(widget.space).notifier,
    );
    final existing = widget.voice;
    FishVoice? saved;
    if (existing == null) {
      saved = await library.create(
        name: _name.text,
        referenceId: _referenceId.text,
      );
    } else {
      final renamed = await library.rename(
        voiceId: existing.id,
        name: _name.text,
      );
      if (renamed) {
        final voices = ref
            .read(fishVoiceLibraryControllerProvider(widget.space))
            .voices;
        for (final voice in voices) {
          if (voice.id == existing.id) {
            saved = voice;
            break;
          }
        }
      }
    }
    if (saved != null && mounted) {
      Navigator.of(context).pop(saved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final libraryState = ref.watch(
      fishVoiceLibraryControllerProvider(widget.space),
    );
    final previewState = ref.watch(
      fishVoicePreviewControllerProvider(widget.space),
    );
    final keyState = ref.watch(fishVoiceKeyControllerProvider(widget.space));
    final draftReferenceId = _referenceId.text.trim();
    final canPreview =
        keyState.usable &&
        !previewState.previewing &&
        draftReferenceId.isNotEmpty;
    final previewSucceeded =
        !previewState.previewing &&
        previewState.succeededReferenceId == draftReferenceId &&
        draftReferenceId.isNotEmpty;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _editing ? '编辑 Fish 声音' : '新建 Fish 声音',
                    style: AppType.headline.copyWith(color: tokens.ink),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              key: const Key('fish-voice-name'),
              controller: _name,
              maxLength: 40,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: '名称',
                hintText: '例如：温柔旁白',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextField(
              key: const Key('fish-voice-reference-id'),
              controller: _referenceId,
              readOnly: _editing,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'reference_id',
                hintText: _editing ? null : '粘贴 Fish Audio 声音 ID',
                helperText: _editing ? null : '创建后不可修改，请仔细核对。',
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (_editing) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                'reference_id 创建后不可修改。如需更正，请删除后重新添加。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('fish-voice-preview-draft'),
                onPressed: canPreview ? _preview : null,
                icon: previewState.previewing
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
                  previewState.previewing
                      ? '试听中…'
                      : previewSucceeded
                      ? '再次试听'
                      : '试听草稿',
                ),
              ),
            ),
            if (!keyState.usable)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(switch (keyState.availability) {
                  VoiceKeyAvailability.unreadable =>
                    '无法读取 Fish Key，试听不可用；仍可保存和管理声音。',
                  VoiceKeyAvailability.loading => '正在读取 Fish Key…',
                  VoiceKeyAvailability.missing =>
                    '缺少 Fish Key，试听不可用；仍可保存和管理声音。',
                  VoiceKeyAvailability.ready => '',
                }, style: AppType.caption.copyWith(color: tokens.inkSoft)),
              ),
            if (previewState.errorMessage case final error?) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(error, style: AppType.body.copyWith(color: tokens.redText)),
            ],
            if (libraryState.errorMessage case final error?) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(error, style: AppType.body.copyWith(color: tokens.redText)),
            ],
            const SizedBox(height: AppSpacing.lg),
            FilledButton(
              key: const Key('fish-voice-save'),
              onPressed: libraryState.busy ? null : _save,
              child: Text(libraryState.busy ? '保存中…' : '保存'),
            ),
          ],
        ),
      ),
    );
  }
}
