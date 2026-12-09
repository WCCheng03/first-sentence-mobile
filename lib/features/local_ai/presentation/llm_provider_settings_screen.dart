import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/destructive_action.dart';
import '../../../core/ui/state_views.dart';
import '../../../core/ui/app_card.dart';
import '../application/fish_tts_settings_controller.dart';
import '../application/llm_settings_controller.dart';
import '../application/local_ai_providers.dart';
import '../application/voice_key_controller.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import 'conversation_role_library_screen.dart';
import 'widgets/llm_profile_editor_sheet.dart';

const String _voiceKeyMask = '••••••••••••';

enum LlmSettingsTab {
  roles,
  text,
  voice;

  static LlmSettingsTab fromQuery(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'text' => text,
      'voice' => voice,
      _ => roles,
    };
  }
}

String _fishModelLabel(FishTtsModel model) {
  return switch (model) {
    FishTtsModel.s3Pro => 'S3 Pro · 付费',
    FishTtsModel.s3ProFree => 'S3 Pro Free · 免费',
    FishTtsModel.s21Pro => 'S2.1 Pro · 旧版付费',
    FishTtsModel.s21ProFree => 'S2.1 Pro Free · 旧版免费',
    FishTtsModel.s2Pro => 'S2 Pro · 旧版付费',
    FishTtsModel.drama3 => 'Drama 3 · 旧版付费',
  };
}

/// Conversation roles, text models, and voice services for one space.
///
/// The page renders three independent tabs: role management, switchable text
/// model profiles, and voice-service credentials. Stored keys start masked and
/// are loaded into the field only when the user explicitly asks to reveal them.
class LlmProviderSettingsScreen extends ConsumerStatefulWidget {
  const LlmProviderSettingsScreen({
    super.key,
    this.space,
    this.initialTab = LlmSettingsTab.roles,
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
  final TextEditingController _voiceKeyController = TextEditingController();
  bool _obscureVoiceKey = true;
  bool _voiceKeyUsingStored = false;
  bool _voiceKeyRevealed = false;
  bool _revealingVoiceKey = false;
  final TextEditingController _fishKeyField = TextEditingController();
  FishTtsModel _fishModel = FishTtsModel.s3Pro;
  bool _fishKeyUsingStored = false;

  /// True while the editor sheet is open. The sheet owns the status line then,
  /// so the page stays quiet instead of repeating the same message.
  bool _editorOpen = false;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        return;
      }
      await Future.wait([
        ref.read(llmSettingsControllerProvider(_space).notifier).load(),
        ref.read(fishTtsSettingsControllerProvider(_space).notifier).load(),
        ref.read(mimoVoiceKeyControllerProvider(_space).notifier).load(),
        ref.read(fishVoiceKeyControllerProvider(_space).notifier).load(),
      ]);
      if (!mounted) {
        return;
      }
      _syncVoiceKeyState(
        ref.read(mimoVoiceKeyControllerProvider(_space)).availability ==
            VoiceKeyAvailability.ready,
      );
      _syncFishState(ref.read(fishTtsSettingsControllerProvider(_space)));
    });
  }

  @override
  void dispose() {
    _voiceKeyController.dispose();
    _fishKeyField.dispose();
    super.dispose();
  }

  LlmSettingsController get _controller =>
      ref.read(llmSettingsControllerProvider(_space).notifier);

  FishTtsSettingsController get _fishController =>
      ref.read(fishTtsSettingsControllerProvider(_space).notifier);

  VoiceKeyController get _mimoKeyController =>
      ref.read(mimoVoiceKeyControllerProvider(_space).notifier);

  VoiceKeyController get _fishKeyController =>
      ref.read(fishVoiceKeyControllerProvider(_space).notifier);

  Future<void> _openEditor({LlmProfile? profile}) async {
    setState(() => _editorOpen = true);
    try {
      await LlmProfileEditorSheet.show(
        context,
        space: _space,
        profile: profile,
      );
    } finally {
      if (mounted) {
        setState(() => _editorOpen = false);
      }
    }
  }

  Future<void> _selectProfile(String id) async {
    await _controller.selectProfile(id);
  }

  Future<void> _testProfile(LlmProfile profile) async {
    await _controller.testConnection(
      input: profile.toInput(),
      // A blank key makes the controller read the stored key for this single
      // request only; it never reaches the widget tree.
      apiKey: null,
      profileId: profile.id,
    );
  }

  Future<void> _clearProfileKey(LlmProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除 API Key？'),
        content: Text('将清除“${profile.displayName}”保存的 API Key，配置本身会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _controller.clearProfileApiKey(profile.id);
  }

  Future<void> _deleteProfile(LlmProfile profile) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除模型配置？'),
        content: Text(
          '将删除“${profile.displayName}”及其保存的 API Key。删除后不会自动切换到其他配置。',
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
    await _controller.deleteProfile(profile.id);
  }

  void _syncVoiceKeyState(bool configured) {
    if (!mounted) {
      return;
    }
    if (configured &&
        !_voiceKeyUsingStored &&
        _voiceKeyController.text.isEmpty) {
      setState(() {
        _voiceKeyUsingStored = true;
        _voiceKeyRevealed = false;
        _voiceKeyController.text = _voiceKeyMask;
        _voiceKeyController.selection = TextSelection.collapsed(
          offset: _voiceKeyController.text.length,
        );
      });
    } else if (!configured && _voiceKeyUsingStored) {
      setState(() {
        _voiceKeyUsingStored = false;
        _voiceKeyRevealed = false;
        _voiceKeyController.clear();
      });
    }
  }

  Future<void> _toggleVoiceKeyVisibility() async {
    if (_revealingVoiceKey) {
      return;
    }
    if (_voiceKeyUsingStored && _voiceKeyRevealed) {
      setState(() {
        _obscureVoiceKey = true;
        _voiceKeyRevealed = false;
        _voiceKeyController.text = _voiceKeyMask;
        _voiceKeyController.selection = TextSelection.collapsed(
          offset: _voiceKeyController.text.length,
        );
      });
      return;
    }
    if (_voiceKeyUsingStored) {
      setState(() => _revealingVoiceKey = true);
      try {
        final storedKey = await _mimoKeyController.readForReveal();
        if (!mounted) {
          return;
        }
        if (storedKey == null || storedKey.trim().isEmpty) {
          setState(() => _revealingVoiceKey = false);
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法读取已保存的语音 API Key')));
          return;
        }
        setState(() {
          _revealingVoiceKey = false;
          _obscureVoiceKey = false;
          _voiceKeyRevealed = true;
          _voiceKeyController.text = storedKey.trim();
          _voiceKeyController.selection = TextSelection.collapsed(
            offset: _voiceKeyController.text.length,
          );
        });
      } catch (_) {
        if (mounted) {
          setState(() => _revealingVoiceKey = false);
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('无法读取已保存的语音 API Key')));
        }
      }
      return;
    }
    setState(() => _obscureVoiceKey = !_obscureVoiceKey);
  }

  void _onVoiceKeyChanged(String value) {
    if (!_voiceKeyUsingStored) {
      return;
    }
    if (value == _voiceKeyMask) {
      return;
    }
    setState(() {
      _voiceKeyUsingStored = false;
      _voiceKeyRevealed = false;
    });
  }

  Future<void> _saveVoiceKey() async {
    final state = ref.read(mimoVoiceKeyControllerProvider(_space));
    if (state.busy) {
      return;
    }
    FocusScope.of(context).unfocus();
    await _mimoKeyController.save(_voiceKeyController.text);
    if (mounted && ref.read(mimoVoiceKeyControllerProvider(_space)).usable) {
      setState(() {
        _voiceKeyUsingStored = true;
        _voiceKeyRevealed = false;
        _voiceKeyController.text = _voiceKeyMask;
        _voiceKeyController.selection = TextSelection.collapsed(
          offset: _voiceKeyController.text.length,
        );
      });
    }
  }

  Future<void> _clearVoiceKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除语音 Key？'),
        content: const Text('将清除 MiMo 语音合成与识别使用的 API Key，不影响文本模型配置。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _mimoKeyController.clear();
    if (mounted) {
      setState(() {
        _voiceKeyUsingStored = false;
        _voiceKeyRevealed = false;
        _voiceKeyController.clear();
      });
    }
  }

  void _syncFishState(FishTtsSettingsState state) {
    if (!mounted) {
      return;
    }
    final keyConfigured = ref
        .read(fishVoiceKeyControllerProvider(_space))
        .usable;
    setState(() {
      _fishModel = state.model;
      if (keyConfigured && _fishKeyField.text.isEmpty) {
        _showFishStoredMask();
      } else if (!keyConfigured && _fishKeyUsingStored) {
        _fishKeyUsingStored = false;
        _fishKeyField.clear();
      }
    });
  }

  void _showFishStoredMask() {
    _fishKeyUsingStored = true;
    _fishKeyField.text = _voiceKeyMask;
    _fishKeyField.selection = TextSelection.collapsed(
      offset: _fishKeyField.text.length,
    );
  }

  void _onFishKeyChanged(String value) {
    if (!_fishKeyUsingStored) {
      return;
    }
    if (value == _voiceKeyMask) {
      return;
    }
    setState(() {
      _fishKeyUsingStored = false;
    });
  }

  Future<void> _saveFishKey() async {
    final state = ref.read(fishVoiceKeyControllerProvider(_space));
    if (state.busy) {
      return;
    }
    FocusScope.of(context).unfocus();
    await _fishKeyController.save(_fishKeyField.text);
    if (!mounted) {
      return;
    }
    final next = ref.read(fishVoiceKeyControllerProvider(_space));
    if (next.usable) {
      setState(_showFishStoredMask);
    }
  }

  Future<void> _saveFishConfig() async {
    final state = ref.read(fishTtsSettingsControllerProvider(_space));
    if (state.loading || state.busy) {
      return;
    }
    final changed = _fishModel != state.model;
    if (state.fishSessionCount > 0 && changed) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('保存 Fish 配置？'),
          content: const Text('修改只影响之后新建的 Fish 对话。已有 Fish 对话保留其配置快照。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) {
        return;
      }
    }
    FocusScope.of(context).unfocus();
    await _fishController.saveConfig(model: _fishModel);
    if (!mounted) {
      return;
    }
    final next = ref.read(fishTtsSettingsControllerProvider(_space));
    if (next.errorMessage == null) {
      _syncFishState(next);
    }
  }

  Future<void> _openFishVoiceLibrary() async {
    await context.push('/local-ai/fish-voices');
    if (mounted) {
      await _fishController.load();
    }
  }

  Future<void> _clearFishKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除 Fish Key？'),
        content: const Text(
          '将清除 Fish Audio API Key。Fish 声音库会保留，'
          '但试听和新建 Fish 对话会暂时不可用。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: destructiveFilledButtonStyle(context),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _fishKeyController.clear();
    if (!mounted) {
      return;
    }
    final next = ref.read(fishVoiceKeyControllerProvider(_space));
    setState(() {
      if (next.usable) {
        _showFishStoredMask();
      } else {
        _fishKeyUsingStored = false;
        _fishKeyField.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final provider = llmSettingsControllerProvider(_space);
    final state = ref.watch(provider);
    final fishProvider = fishTtsSettingsControllerProvider(_space);
    final fishState = ref.watch(fishProvider);
    final mimoKeyState = ref.watch(mimoVoiceKeyControllerProvider(_space));
    final fishKeyState = ref.watch(fishVoiceKeyControllerProvider(_space));
    final textBusy = state.loading || state.busy || state.testingConnection;
    final mimoKeyBusy =
        mimoKeyState.busy ||
        _revealingVoiceKey ||
        mimoKeyState.availability == VoiceKeyAvailability.loading;
    final fishBusy = fishState.loading || fishState.busy;
    final fishKeyBusy =
        fishKeyState.busy ||
        fishKeyState.availability == VoiceKeyAvailability.loading;
    final status = _editorOpen ? null : llmStatusLine(state);

    return DefaultTabController(
      length: 3,
      initialIndex: widget.initialTab.index,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('AI 服务设置'),
          bottom: TabBar(
            tabs: const [
              Tab(key: Key('settings-tab-roles'), text: '对话角色'),
              Tab(key: Key('settings-tab-text'), text: '文本模型'),
              Tab(key: Key('settings-tab-voice'), text: '语音服务'),
            ],
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              if (status != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.lg,
                    AppSpacing.md,
                    AppSpacing.lg,
                    AppSpacing.md,
                  ),
                  child: LlmStatusBanner(
                    message: status.message,
                    isError: status.isError,
                  ),
                ),
              Expanded(
                child: TabBarView(
                  children: [
                    ConversationRoleLibraryScreen(
                      space: _space,
                      embedded: true,
                    ),
                    _buildTextTab(context, state, textBusy),
                    _buildVoiceTab(
                      context,
                      fishState,
                      mimoKeyState,
                      fishKeyState,
                      mimoKeyBusy,
                      fishBusy,
                      fishKeyBusy,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTextTab(
    BuildContext context,
    LlmSettingsState state,
    bool busy,
  ) {
    if (state.loading) {
      return const LoadingView(message: '正在加载文本模型…');
    }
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
              onSetCurrent: () => _selectProfile(profile.id),
              onEdit: () => _openEditor(profile: profile),
              onTest: () => _testProfile(profile),
              onClearKey: () => _clearProfileKey(profile),
              onDelete: () => _deleteProfile(profile),
            ),
          ),
      ],
    );
  }

  Widget _buildVoiceTab(
    BuildContext context,
    FishTtsSettingsState fishState,
    VoiceKeyState mimoKeyState,
    VoiceKeyState fishKeyState,
    bool mimoKeyBusy,
    bool fishBusy,
    bool fishKeyBusy,
  ) {
    final tokens = context.tokens;
    final mimoConfigured =
        mimoKeyState.availability == VoiceKeyAvailability.ready;
    final fishConfigured =
        fishKeyState.availability == VoiceKeyAvailability.ready;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      children: [
        Text('语音服务', style: AppType.headline.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.md),
        Text('MiMo', style: AppType.headline.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('voice-api-key'),
                controller: _voiceKeyController,
                enabled: !mimoKeyBusy,
                obscureText: _obscureVoiceKey,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                onTap: _voiceKeyUsingStored
                    ? () {
                        _voiceKeyController.selection = TextSelection(
                          baseOffset: 0,
                          extentOffset: _voiceKeyController.text.length,
                        );
                      }
                    : null,
                onChanged: _onVoiceKeyChanged,
                decoration: InputDecoration(
                  labelText: 'MiMo API Key *',
                  hintText: '输入 MiMo API Key',
                  helperText: _voiceKeyUsingStored ? '已保存，可查看或替换' : '仅保存在本机',
                  suffixIcon: IconButton(
                    tooltip: _obscureVoiceKey ? '显示 Key' : '隐藏 Key',
                    onPressed: mimoKeyBusy ? null : _toggleVoiceKeyVisibility,
                    icon: Icon(
                      _obscureVoiceKey
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      key: const Key('voice-save'),
                      onPressed: mimoKeyBusy || _voiceKeyUsingStored
                          ? null
                          : _saveVoiceKey,
                      child: Text(_voiceKeyUsingStored ? '已保存' : '保存'),
                    ),
                  ),
                  if (mimoConfigured) ...[
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: mimoKeyBusy ? null : _clearVoiceKey,
                        child: const Text('清除 Key'),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                switch (mimoKeyState.availability) {
                  VoiceKeyAvailability.ready => '已保存（未验证）',
                  VoiceKeyAvailability.unreadable => '读取失败，请重试',
                  VoiceKeyAvailability.loading => '正在读取…',
                  VoiceKeyAvailability.missing => '未配置',
                },
                style: AppType.caption.copyWith(
                  color: mimoConfigured
                      ? tokens.greenText
                      : mimoKeyState.availability ==
                            VoiceKeyAvailability.unreadable
                      ? tokens.redText
                      : tokens.inkSoft,
                ),
              ),
              if (mimoKeyState.errorMessage case final error?) ...[
                const SizedBox(height: AppSpacing.sm),
                LlmStatusBanner(message: error, isError: true),
              ],
              const SizedBox(height: AppSpacing.md),
              Divider(height: 1, color: tokens.line),
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('voice-library-management'),
                  onPressed: mimoKeyBusy
                      ? null
                      : () => context.push('/local-ai/voices'),
                  icon: const Icon(Icons.library_music_outlined, size: 18),
                  label: const Text('管理声音'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text('Fish Audio', style: AppType.headline.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const Key('fish-api-key'),
                controller: _fishKeyField,
                enabled: !fishKeyBusy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                onTap: _fishKeyUsingStored
                    ? () {
                        _fishKeyField.selection = TextSelection(
                          baseOffset: 0,
                          extentOffset: _fishKeyField.text.length,
                        );
                      }
                    : null,
                onChanged: _onFishKeyChanged,
                decoration: InputDecoration(
                  labelText: 'Fish Audio API Key *',
                  hintText: '输入 Fish Audio API Key',
                  helperText: _fishKeyUsingStored
                      ? '已保存，可输入新 Key 替换'
                      : '仅保存在本机',
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      key: const Key('fish-save-key'),
                      onPressed: fishKeyBusy || _fishKeyUsingStored
                          ? null
                          : _saveFishKey,
                      child: Text(_fishKeyUsingStored ? 'Key 已保存' : '保存 Key'),
                    ),
                  ),
                  if (fishConfigured) ...[
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('fish-clear-key'),
                        onPressed: fishKeyBusy ? null : _clearFishKey,
                        child: const Text('清除 Key'),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                switch (fishKeyState.availability) {
                  VoiceKeyAvailability.ready => '已保存（未验证）',
                  VoiceKeyAvailability.unreadable => '读取失败，请重试',
                  VoiceKeyAvailability.loading => '正在读取…',
                  VoiceKeyAvailability.missing => '未配置',
                },
                style: AppType.caption.copyWith(
                  color: fishConfigured
                      ? tokens.greenText
                      : fishKeyState.availability ==
                            VoiceKeyAvailability.unreadable
                      ? tokens.redText
                      : tokens.inkSoft,
                ),
              ),
              if (fishKeyState.errorMessage case final error?) ...[
                const SizedBox(height: AppSpacing.sm),
                LlmStatusBanner(message: error, isError: true),
              ],
              const SizedBox(height: AppSpacing.lg),
              Divider(height: 1, color: tokens.line),
              const SizedBox(height: AppSpacing.lg),
              DropdownButtonFormField<FishTtsModel>(
                key: const Key('fish-model'),
                initialValue: _fishModel,
                decoration: const InputDecoration(labelText: 'Fish 模型'),
                items: [
                  for (final model in FishTtsModel.values)
                    DropdownMenuItem(
                      key: Key('fish-model-option-${model.wireId}'),
                      value: model,
                      child: Text(_fishModelLabel(model)),
                    ),
                ],
                onChanged: fishBusy
                    ? null
                    : (model) {
                        if (model == null) {
                          return;
                        }
                        setState(() => _fishModel = model);
                      },
              ),
              const SizedBox(height: AppSpacing.md),
              FilledButton(
                key: const Key('fish-save-config'),
                onPressed: fishBusy ? null : _saveFishConfig,
                child: const Text('保存配置'),
              ),
              if (fishState.errorMessage case final error?) ...[
                const SizedBox(height: AppSpacing.md),
                LlmStatusBanner(message: error, isError: true),
              ],
              const SizedBox(height: AppSpacing.lg),
              Divider(height: 1, color: tokens.line),
              const SizedBox(height: AppSpacing.lg),
              Text(
                'Fish 声音库',
                style: AppType.body.copyWith(
                  color: tokens.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '已保存 ${fishState.fishVoiceCount} 个声音',
                style: AppType.body.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.sm),
              OutlinedButton.icon(
                key: const Key('fish-voice-management'),
                onPressed: fishBusy ? null : _openFishVoiceLibrary,
                icon: const Icon(Icons.library_music_outlined, size: 18),
                label: const Text('管理声音'),
              ),
            ],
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
                ? '当前没有可用的文本模型。请选择一个配置，在选好之前文本 AI 会停用，不会自动切换到其他配置。'
                : '还没有配置文本模型。添加后，聊天、结构化对话、上下文摘要和资料解析都会使用当前配置。',
            style: AppType.body.copyWith(color: tokens.inkSoft),
          ),
        ],
      ),
    );
  }
}

enum _ProfileMenuAction { test, clearKey, delete }

class _ProfileCard extends StatelessWidget {
  const _ProfileCard({
    required this.profile,
    required this.isActive,
    required this.busy,
    required this.onSetCurrent,
    required this.onEdit,
    required this.onTest,
    required this.onClearKey,
    required this.onDelete,
  });

  final LlmProfile profile;
  final bool isActive;
  final bool busy;
  final VoidCallback onSetCurrent;
  final VoidCallback onEdit;
  final VoidCallback onTest;
  final VoidCallback onClearKey;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return AppCard(
      key: ValueKey('llm-profile-${profile.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  profile.displayName,
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
              ),
              if (isActive)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: AppSpacing.xs,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.green.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    '当前',
                    style: AppType.caption.copyWith(color: tokens.greenText),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '${_protocolLabel(profile.protocol)} · ${profile.modelId}',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            profile.baseUrl,
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
          Divider(height: AppSpacing.xl, color: tokens.line),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              if (!isActive)
                TextButton.icon(
                  key: Key('llm-profile-set-current-${profile.id}'),
                  onPressed: busy ? null : onSetCurrent,
                  icon: const Icon(Icons.check_circle_outline, size: 18),
                  label: const Text('设为当前'),
                ),
              TextButton.icon(
                key: Key('llm-profile-edit-${profile.id}'),
                onPressed: busy ? null : onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('编辑'),
              ),
              if (isActive)
                TextButton.icon(
                  key: Key('llm-profile-test-${profile.id}'),
                  onPressed: busy ? null : onTest,
                  icon: const Icon(Icons.network_check_outlined, size: 18),
                  label: const Text('测试连接'),
                ),
              PopupMenuButton<_ProfileMenuAction>(
                key: Key('llm-profile-more-${profile.id}'),
                tooltip: '更多操作',
                enabled: !busy,
                onSelected: (action) {
                  switch (action) {
                    case _ProfileMenuAction.test:
                      onTest();
                    case _ProfileMenuAction.clearKey:
                      onClearKey();
                    case _ProfileMenuAction.delete:
                      onDelete();
                  }
                },
                itemBuilder: (context) => [
                  if (!isActive)
                    PopupMenuItem(
                      key: Key('llm-profile-test-${profile.id}'),
                      value: _ProfileMenuAction.test,
                      child: const Text('测试连接'),
                    ),
                  PopupMenuItem(
                    key: Key('llm-profile-clear-key-${profile.id}'),
                    value: _ProfileMenuAction.clearKey,
                    child: const Text('清除 Key'),
                  ),
                  PopupMenuItem(
                    key: Key('llm-profile-delete-${profile.id}'),
                    value: _ProfileMenuAction.delete,
                    child: Text(
                      '删除配置',
                      style: TextStyle(color: context.tokens.redText),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _protocolLabel(LlmProtocol protocol) {
    return switch (protocol) {
      LlmProtocol.openAiChatCompletions => 'OpenAI 兼容',
      LlmProtocol.anthropicMessages => 'Anthropic 兼容',
    };
  }
}
