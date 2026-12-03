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
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import '../domain/tts_provider.dart';
import 'widgets/llm_profile_editor_sheet.dart';

const String _voiceKeyMask = '••••••••••••';

String _fishModelLabel(FishTtsModel model) {
  return switch (model) {
    FishTtsModel.s3Pro => 'S3 Pro · 付费',
    FishTtsModel.s3ProFree => 'S3 Pro Free · 免费',
    FishTtsModel.s21Pro => 'S2.1 Pro · 旧版付费',
    FishTtsModel.s21ProFree => 'S2.1 Pro Free · 旧版免费',
    FishTtsModel.s2Pro => 'S2 Pro · 旧版付费',
    FishTtsModel.drama3 => 'Drama 3 · 旧版',
  };
}

/// Text model and voice service settings for one space.
///
/// The page renders two independent sections: switchable text model profiles
/// (protocol, endpoint, model, per-profile key) and the separate MiMo voice
/// key. Stored keys start masked and are loaded into the field only when the
/// user explicitly asks to reveal them.
class LlmProviderSettingsScreen extends ConsumerStatefulWidget {
  const LlmProviderSettingsScreen({super.key, this.space});

  final SpaceId? space;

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
  final TextEditingController _fishKeyController = TextEditingController();
  final TextEditingController _fishReferenceController =
      TextEditingController();
  FishTtsModel _fishModel = FishTtsModel.s3Pro;
  bool _obscureFishKey = true;
  bool _fishKeyUsingStored = false;
  bool _fishKeyRevealed = false;
  bool _revealingFishKey = false;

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
      ]);
      if (!mounted) {
        return;
      }
      _syncVoiceKeyState(
        ref.read(llmSettingsControllerProvider(_space)).voiceConfigured,
      );
      _syncFishState(ref.read(fishTtsSettingsControllerProvider(_space)));
    });
  }

  @override
  void dispose() {
    _voiceKeyController.dispose();
    _fishKeyController.dispose();
    _fishReferenceController.dispose();
    super.dispose();
  }

  LlmSettingsController get _controller =>
      ref.read(llmSettingsControllerProvider(_space).notifier);

  FishTtsSettingsController get _fishController =>
      ref.read(fishTtsSettingsControllerProvider(_space).notifier);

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
        final storedKey = await ref.read(mimoKeyStoreProvider).read(_space);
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
    final state = ref.read(llmSettingsControllerProvider(_space));
    if (state.loading || state.busy || state.testingConnection) {
      return;
    }
    FocusScope.of(context).unfocus();
    await _controller.saveVoiceKey(_voiceKeyController.text);
    if (mounted &&
        ref.read(llmSettingsControllerProvider(_space)).voiceConfigured) {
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
    await _controller.clearVoiceKey();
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
    setState(() {
      _fishReferenceController.text = state.referenceId;
      _fishReferenceController.selection = TextSelection.collapsed(
        offset: _fishReferenceController.text.length,
      );
      _fishModel = state.model;
      if (state.keyConfigured && _fishKeyController.text.isEmpty) {
        _showFishStoredMask();
      } else if (!state.keyConfigured && _fishKeyUsingStored) {
        _fishKeyUsingStored = false;
        _fishKeyRevealed = false;
        _obscureFishKey = true;
        _fishKeyController.clear();
      }
    });
  }

  void _showFishStoredMask() {
    _fishKeyUsingStored = true;
    _fishKeyRevealed = false;
    _obscureFishKey = true;
    _fishKeyController.text = _voiceKeyMask;
    _fishKeyController.selection = TextSelection.collapsed(
      offset: _fishKeyController.text.length,
    );
  }

  Future<void> _toggleFishKeyVisibility() async {
    if (_revealingFishKey) {
      return;
    }
    if (_fishKeyUsingStored && _fishKeyRevealed) {
      setState(() {
        _obscureFishKey = true;
        _showFishStoredMask();
      });
      return;
    }
    if (_fishKeyUsingStored) {
      setState(() => _revealingFishKey = true);
      try {
        final storedKey = await ref.read(fishTtsKeyStoreProvider).read(_space);
        if (!mounted) {
          return;
        }
        if (storedKey == null || storedKey.trim().isEmpty) {
          setState(() => _revealingFishKey = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法读取已保存的 Fish Audio API Key')),
          );
          return;
        }
        setState(() {
          _revealingFishKey = false;
          _obscureFishKey = false;
          _fishKeyRevealed = true;
          _fishKeyController.text = storedKey.trim();
          _fishKeyController.selection = TextSelection.collapsed(
            offset: _fishKeyController.text.length,
          );
        });
      } catch (_) {
        if (mounted) {
          setState(() => _revealingFishKey = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('无法读取已保存的 Fish Audio API Key')),
          );
        }
      }
      return;
    }
    setState(() => _obscureFishKey = !_obscureFishKey);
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
      _fishKeyRevealed = false;
    });
  }

  Future<void> _saveFishKey() async {
    final state = ref.read(fishTtsSettingsControllerProvider(_space));
    if (state.loading || state.busy || state.previewing) {
      return;
    }
    FocusScope.of(context).unfocus();
    await _fishController.saveKey(_fishKeyController.text);
    if (!mounted) {
      return;
    }
    final next = ref.read(fishTtsSettingsControllerProvider(_space));
    if (next.keyConfigured) {
      setState(_showFishStoredMask);
    }
  }

  Future<void> _saveFishConfig() async {
    final state = ref.read(fishTtsSettingsControllerProvider(_space));
    if (state.loading || state.busy || state.previewing) {
      return;
    }
    final referenceId = _fishReferenceController.text.trim();
    final changed =
        referenceId != state.referenceId || _fishModel != state.model;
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
    await _fishController.saveConfig(
      referenceId: referenceId,
      model: _fishModel,
    );
    if (!mounted) {
      return;
    }
    final next = ref.read(fishTtsSettingsControllerProvider(_space));
    if (next.errorMessage == null) {
      _syncFishState(next);
    }
  }

  Future<void> _clearFishKey() async {
    final state = ref.read(fishTtsSettingsControllerProvider(_space));
    final consequence = state.fishSessionCount > 0
        ? '已有 Fish 对话会立即失去 Fish 语音合成能力。'
        : '模型和 reference_id 配置会保留。';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除 Fish Key？'),
        content: Text('将清除 Fish Audio API Key。$consequence'),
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
    await _fishController.clearKey();
    if (!mounted) {
      return;
    }
    final next = ref.read(fishTtsSettingsControllerProvider(_space));
    setState(() {
      if (next.keyConfigured) {
        _showFishStoredMask();
      } else {
        _fishKeyUsingStored = false;
        _fishKeyRevealed = false;
        _obscureFishKey = true;
        _fishKeyController.clear();
      }
    });
  }

  @override
  @override
  Widget build(BuildContext context) {
    final provider = llmSettingsControllerProvider(_space);
    final state = ref.watch(provider);
    final fishProvider = fishTtsSettingsControllerProvider(_space);
    final fishState = ref.watch(fishProvider);
    final busy =
        state.loading ||
        state.busy ||
        state.testingConnection ||
        _revealingVoiceKey ||
        fishState.loading ||
        fishState.busy ||
        fishState.previewing ||
        _revealingFishKey;
    final status = _editorOpen ? null : llmStatusLine(state);

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('AI 服务设置'),
          bottom: TabBar(
            tabs: const [
              Tab(key: Key('settings-tab-text'), text: '文本模型'),
              Tab(key: Key('settings-tab-voice'), text: '语音服务'),
            ],
          ),
        ),
        body: SafeArea(
          child: state.loading || fishState.loading
              ? const LoadingView(message: '正在加载数据…')
              : Column(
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
                          _buildTextTab(context, state, busy),
                          _buildVoiceTab(context, state, fishState, busy),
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
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      children: [
        SectionHeader(
          eyebrow: 'TEXT MODEL',
          title: '文本模型',
          trailing: TextButton.icon(
            onPressed: busy ? null : () => _openEditor(),
            icon: const Icon(Icons.add, size: 18),
            label: const Text('添加模型'),
          ),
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
    LlmSettingsState state,
    FishTtsSettingsState fishState,
    bool busy,
  ) {
    final tokens = context.tokens;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.lg,
        AppSpacing.xl,
      ),
      children: [
        const SectionHeader(eyebrow: 'VOICE', title: '语音服务'),
        const SizedBox(height: AppSpacing.md),
        AppCard(
          muted: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.call_split, color: tokens.primary),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  '每个对话单独选择 MiMo 或 Fish Audio。Fish 对话不使用对话角色；角色管理仅用于 MiMo。',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text('MiMo', style: AppType.headline.copyWith(color: tokens.ink)),
        const SizedBox(height: AppSpacing.sm),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'MiMo 语音 Key 只用于语音合成、识别与声音克隆，仅保存在本机安全存储；不影响文本模型配置。',
                style: AppType.body.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const Key('voice-api-key'),
                controller: _voiceKeyController,
                enabled: !busy,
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
                  helperText: _voiceKeyUsingStored
                      ? '已保存；点击眼睛图标可查看原 Key，输入新 Key 可替换'
                      : '只保存在本机安全存储，不会写入日志或导出',
                  suffixIcon: IconButton(
                    tooltip: _obscureVoiceKey ? '显示 Key' : '隐藏 Key',
                    onPressed: busy ? null : _toggleVoiceKeyVisibility,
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
                      onPressed: busy || _voiceKeyUsingStored
                          ? null
                          : _saveVoiceKey,
                      child: Text(_voiceKeyUsingStored ? '已保存' : '保存'),
                    ),
                  ),
                  if (state.voiceConfigured) ...[
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: busy ? null : _clearVoiceKey,
                        child: const Text('清除 Key'),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                state.voiceConfigured ? '已保存（未验证）' : '未配置',
                style: AppType.caption.copyWith(
                  color: state.voiceConfigured
                      ? tokens.greenText
                      : tokens.inkSoft,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Divider(height: 1, color: tokens.line),
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('voice-conversation-role-management'),
                  onPressed: busy
                      ? null
                      : () => context.push('/local-ai/conversation-roles'),
                  icon: const Icon(Icons.manage_accounts_outlined, size: 18),
                  label: const Text('管理对话角色'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        AppCard(
          muted: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lock_outline, color: tokens.primary),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  'Key 只保存在本机安全存储中，不进入数据库、日志、学习备份或语音配置导出。当前配置失效时不会自动切换到其他配置。',
                  style: AppType.body.copyWith(color: tokens.inkSoft),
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
              Text(
                'Fish 对话会直接使用这里的 API Key、模型和 reference_id。配置修改只影响之后新建的对话。',
                style: AppType.body.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const Key('fish-api-key'),
                controller: _fishKeyController,
                enabled: !busy,
                obscureText: _obscureFishKey,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                onTap: _fishKeyUsingStored
                    ? () {
                        _fishKeyController.selection = TextSelection(
                          baseOffset: 0,
                          extentOffset: _fishKeyController.text.length,
                        );
                      }
                    : null,
                onChanged: _onFishKeyChanged,
                decoration: InputDecoration(
                  labelText: 'Fish Audio API Key *',
                  hintText: '输入 Fish Audio API Key',
                  helperText: _fishKeyUsingStored
                      ? '已保存；点击眼睛图标可查看原 Key，输入新 Key 可替换'
                      : '只保存在本机安全存储，不会写入日志或导出',
                  suffixIcon: IconButton(
                    tooltip: _obscureFishKey ? '显示 Fish Key' : '隐藏 Fish Key',
                    onPressed: busy ? null : _toggleFishKeyVisibility,
                    icon: Icon(
                      _obscureFishKey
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
                      key: const Key('fish-save-key'),
                      onPressed: busy || _fishKeyUsingStored
                          ? null
                          : _saveFishKey,
                      child: Text(_fishKeyUsingStored ? 'Key 已保存' : '保存 Key'),
                    ),
                  ),
                  if (fishState.keyConfigured) ...[
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('fish-clear-key'),
                        onPressed: busy ? null : _clearFishKey,
                        child: const Text('清除 Key'),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                fishState.keyConfigured ? 'API Key 已保存' : 'API Key 未配置',
                style: AppType.caption.copyWith(
                  color: fishState.keyConfigured
                      ? tokens.greenText
                      : tokens.inkSoft,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Divider(height: 1, color: tokens.line),
              const SizedBox(height: AppSpacing.lg),
              TextField(
                key: const Key('fish-reference-id'),
                controller: _fishReferenceController,
                enabled: !busy,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: 'reference_id *',
                  hintText: '输入 Fish Audio voice reference_id',
                  helperText: '用于新建 Fish 对话的声音引用，保存后会去除首尾空格',
                ),
              ),
              const SizedBox(height: AppSpacing.md),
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
                onChanged: busy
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
                onPressed: busy ? null : _saveFishConfig,
                child: const Text('保存配置'),
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('fish-preview'),
                      onPressed:
                          busy ||
                              !fishState.keyConfigured ||
                              fishState.referenceId.trim().isEmpty
                          ? null
                          : _fishController.preview,
                      icon: fishState.previewing
                          ? const SizedBox.square(
                              dimension: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.play_arrow_outlined, size: 18),
                      label: Text(fishState.previewing ? '正在试听…' : '试听'),
                    ),
                  ),
                ],
              ),
              if (!fishState.keyConfigured ||
                  fishState.referenceId.trim().isEmpty) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '保存 API Key 和 reference_id 后可试听',
                  style: AppType.caption.copyWith(color: tokens.inkSoft),
                ),
              ],
              if (fishState.previewSucceeded) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '试听成功',
                  style: AppType.caption.copyWith(color: tokens.greenText),
                ),
              ],
              if (fishState.errorMessage case final error?) ...[
                const SizedBox(height: AppSpacing.md),
                LlmStatusBanner(message: error, isError: true),
              ],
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
      spineColor: tokens.amber,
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
      spineColor: isActive ? tokens.green : null,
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
