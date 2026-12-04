import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/local_ai_providers.dart';
import '../application/voice_profile_editor_controller.dart';
import '../domain/space_id.dart';
import 'llm_provider_settings_screen.dart';
import 'widgets/voice_profile_audio_section.dart';

/// Independent MiMo voice profile editor.
class VoiceProfileEditorScreen extends ConsumerStatefulWidget {
  const VoiceProfileEditorScreen({super.key, this.space, this.profileId});

  static const String route = '/local-ai/voice-editor';

  final SpaceId? space;
  final String? profileId;

  @override
  ConsumerState<VoiceProfileEditorScreen> createState() =>
      _VoiceProfileEditorScreenState();
}

class _VoiceProfileEditorScreenState
    extends ConsumerState<VoiceProfileEditorScreen> {
  late final SpaceId _space;
  late final TextEditingController _nameController;
  bool _initialized = false;
  bool _dirty = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    _nameController = TextEditingController();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _initializeDraft();
    });
  }

  VoiceProfileEditorController get _controller =>
      ref.read(voiceProfileEditorControllerProvider(_space).notifier);

  Future<void> _initializeDraft() async {
    final profileId = widget.profileId;
    if (profileId == null) {
      _controller.startCreate();
      if (mounted) {
        setState(() {
          _initialized = true;
          _dirty = false;
        });
      }
      return;
    }
    try {
      final profile = await ref
          .read(localVoiceRepositoryProvider)
          .getProfile(_space, profileId);
      if (!mounted) {
        return;
      }
      if (profile == null) {
        setState(() => _loadError = '未找到该声音');
        return;
      }
      _controller.startEdit(profile);
      _nameController.text = profile.name;
      setState(() {
        _initialized = true;
        _dirty = false;
      });
    } on Object {
      if (mounted) {
        setState(() => _loadError = '读取声音失败，请重试');
      }
    }
  }

  Future<void> _save() async {
    final saved = await _controller.save();
    if (!mounted || saved == null) {
      return;
    }
    setState(() => _dirty = false);
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop(saved);
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已保存')));
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LlmProviderSettingsScreen(
          space: _space,
          initialTab: LlmSettingsTab.voice,
        ),
      ),
    );
  }

  Future<void> _confirmLeave() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('离开编辑？'),
        content: const Text('当前修改尚未保存，离开后将丢失。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('放弃修改'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      setState(() => _dirty = false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).pop();
        }
      });
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(voiceProfileEditorControllerProvider(_space));
    final draft = state.draft;
    if (_initialized &&
        !_nameController.selection.isValid &&
        _nameController.text != draft.name) {
      _nameController.text = draft.name;
    }
    final title = draft.name.trim().isEmpty
        ? (widget.profileId == null ? '新建声音' : '编辑声音')
        : draft.name.trim();

    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !_dirty) {
          return;
        }
        _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                state.saving
                    ? '保存中…'
                    : (_dirty || draft.profileId == null ? '有未保存修改' : '已保存'),
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ],
          ),
          actions: [
            TextButton(
              key: const Key('voice-profile-save'),
              onPressed: _initialized && !state.saving ? _save : null,
              child: Text(state.saving ? '保存中…' : '保存'),
            ),
          ],
        ),
        body: SafeArea(
          child: !_initialized
              ? _loadError == null
                    ? const LoadingView(message: '正在加载数据…')
                    : Center(
                        child: Text(
                          _loadError!,
                          style: AppType.body.copyWith(color: tokens.redText),
                        ),
                      )
              : ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    if (state.saveError != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: Text(
                          state.saveError!,
                          key: const Key('voice-profile-save-error'),
                          style: AppType.body.copyWith(color: tokens.redText),
                        ),
                      ),
                    AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '基本信息',
                            style: AppType.headline.copyWith(color: tokens.ink),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          TextField(
                            key: const Key('voice-profile-name'),
                            controller: _nameController,
                            maxLength: 40,
                            decoration: const InputDecoration(
                              labelText: '声音名称',
                              hintText: '例如：温柔旁白',
                            ),
                            onChanged: (value) {
                              _controller.setName(value);
                              setState(() => _dirty = true);
                            },
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    VoiceProfileAudioSection(
                      draft: draft,
                      previewing: state.previewing,
                      previewSucceeded: state.previewSucceeded,
                      previewError: state.previewError,
                      onSourceChanged: (kind) {
                        _controller.setSourceKind(kind);
                        setState(() => _dirty = true);
                      },
                      onDesignPromptChanged: (value) {
                        _controller.setDesignPrompt(value);
                        setState(() => _dirty = true);
                      },
                      onPresetVoiceIdChanged: (value) {
                        _controller.setPresetVoiceId(value);
                        setState(() => _dirty = true);
                      },
                      onStyleChanged: (style) {
                        _controller.setStyle(style);
                        setState(() => _dirty = true);
                      },
                      onCloneSample:
                          ({
                            required bytes,
                            required mimeType,
                            required fileName,
                          }) {
                            _controller.setCloneSample(
                              bytes: bytes,
                              mimeType: mimeType,
                              fileName: fileName,
                            );
                            setState(() => _dirty = true);
                          },
                      onClearClone: () {
                        _controller.clearCloneSample();
                        setState(() => _dirty = true);
                      },
                      onPreview: _controller.preview,
                      showSettingsAction: state.previewNeedsSettings,
                      onOpenSettings: _openSettings,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    FilledButton(
                      key: const Key('voice-profile-save-bottom'),
                      onPressed: state.saving ? null : _save,
                      child: Text(state.saving ? '保存中…' : '保存声音'),
                    ),
                    const SizedBox(height: AppSpacing.md),
                  ],
                ),
        ),
      ),
    );
  }
}
