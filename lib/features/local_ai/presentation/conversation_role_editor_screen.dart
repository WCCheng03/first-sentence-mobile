import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/conversation_role_editor_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/conversation_role.dart';
import '../domain/conversation_style.dart';
import '../domain/space_id.dart';
import 'llm_provider_settings_screen.dart';
import 'widgets/conversation_role_audition_view.dart';
import 'widgets/conversation_role_director_section.dart';
import 'widgets/conversation_role_voice_section.dart';
import 'widgets/conversation_role_template_sheet.dart';

/// Editor for one conversation role. Two tabs: 编辑 (quick setup when creating,
/// then basic info / voice / director / compiled prompt) and 试演. The route may
/// pass roleId (edit existing), or templateId+name+brief (quick-create draft);
/// tab=audition lands on the audition tab.
class ConversationRoleEditorScreen extends ConsumerStatefulWidget {
  const ConversationRoleEditorScreen({
    super.key,
    this.space,
    this.roleId,
    this.templateId,
    this.styleId,
    this.name,
    this.brief,
    this.customIdentity,
    this.customStyle,
    this.startInAudition = false,
  });

  final SpaceId? space;
  final String? roleId;
  final String? templateId;
  final String? styleId;
  final String? name;
  final String? brief;
  final String? customIdentity;
  final String? customStyle;
  final bool startInAudition;

  @override
  ConsumerState<ConversationRoleEditorScreen> createState() =>
      _ConversationRoleEditorScreenState();
}

class _ConversationRoleEditorScreenState
    extends ConsumerState<ConversationRoleEditorScreen>
    with TickerProviderStateMixin {
  late final SpaceId _space;
  late final TabController _tabController;
  late final TextEditingController _quickName = TextEditingController();
  late final TextEditingController _quickBrief = TextEditingController();
  late final TextEditingController _promptController = TextEditingController();
  final FocusNode _promptFocus = FocusNode();

  bool _draftCreated = false;
  bool _dirty = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    final quickCreate = _canStartQuickCreate;
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.startInAudition || quickCreate ? 1 : 0,
    );
    final identity = _template;
    final passedName = widget.name?.trim() ?? '';
    final passedBrief = widget.brief?.trim() ?? '';
    _quickName.text = passedName.isNotEmpty
        ? passedName
        : identity?.title ?? '';
    _quickBrief.text = passedBrief;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (widget.roleId != null) {
        _loadRole(widget.roleId!);
      } else if (quickCreate) {
        // The template sheet already collected the name and brief. Compose the
        // deterministic draft immediately so quick-create lands on audition
        // without an extra LLM call or a manual draft-generation step.
        _startCreate();
      }
    });
  }

  ConversationRoleTemplate? get _template =>
      conversationRoleTemplateById(widget.templateId ?? '');

  bool get _isCustomIdentity => widget.templateId == customIdentityTemplateId;

  String? get _identitySourceError {
    final templateId = widget.templateId;
    if (templateId == null) {
      return '请选择角色模板';
    }
    if (templateId == customIdentityTemplateId) {
      final customIdentity = widget.customIdentity?.trim() ?? '';
      if (customIdentity.isEmpty) {
        return '自定义身份不能为空';
      }
      if (customIdentity.runes.length > conversationRoleCreationTextMaxLength) {
        return '自定义身份不能超过 300 个字符';
      }
      return null;
    }
    return conversationRoleTemplateById(templateId) == null ? '身份模板不存在' : null;
  }

  String get _effectiveStyleId {
    final passedStyleId = widget.styleId?.trim() ?? '';
    return passedStyleId.isEmpty ? relaxedCasualStyleId : passedStyleId;
  }

  String? get _styleSourceError {
    final styleId = _effectiveStyleId;
    if (styleId == customStyleTemplateId) {
      final customStyle = widget.customStyle?.trim() ?? '';
      if (customStyle.isEmpty) {
        return '自定义风格不能为空';
      }
      if (customStyle.runes.length > conversationRoleCreationTextMaxLength) {
        return '自定义风格不能超过 300 个字符';
      }
      return null;
    }
    return conversationStyleTemplateById(styleId) == null ? '对话风格模板不存在' : null;
  }

  String? _quickCreateValidationError({
    required String name,
    required String brief,
  }) {
    final identityError = _identitySourceError;
    if (identityError != null) {
      return identityError;
    }
    final styleError = _styleSourceError;
    if (styleError != null) {
      return styleError;
    }
    final trimmedName = name.trim();
    if (trimmedName.isEmpty ||
        trimmedName.runes.length > conversationRoleNameMaxLength) {
      return '角色名不能为空且不能超过 40 个字符';
    }
    if (!_isCustomIdentity &&
        brief.runes.length > conversationRoleCreationTextMaxLength) {
      return '身份补充不能超过 300 个字符';
    }
    return null;
  }

  bool get _canStartQuickCreate {
    return widget.roleId == null &&
        _quickCreateValidationError(
              name: widget.name ?? '',
              brief: widget.brief?.trim() ?? '',
            ) ==
            null;
  }

  ConversationRoleEditorController get _controller =>
      ref.read(conversationRoleEditorControllerProvider(_space).notifier);

  Future<void> _loadRole(String roleId) async {
    try {
      await _controller.loadRole(roleId);
    } on Object {
      if (mounted) {
        setState(() => _loadError = '未找到该对话角色');
      }
    }
  }

  Future<void> _startCreate() async {
    final templateId = widget.templateId;
    final validationError = _quickCreateValidationError(
      name: _quickName.text,
      brief: _quickBrief.text.trim(),
    );
    if (templateId == null || validationError != null) {
      if (mounted) {
        setState(() => _loadError = validationError ?? '请选择角色模板');
      }
      return;
    }
    try {
      await _controller.startCreate(
        templateId: templateId,
        styleId: _effectiveStyleId,
        name: _quickName.text.trim(),
        brief: _quickBrief.text.trim(),
        customIdentity: _isCustomIdentity
            ? widget.customIdentity?.trim() ?? ''
            : '',
        customStyle: _effectiveStyleId == customStyleTemplateId
            ? widget.customStyle?.trim() ?? ''
            : '',
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _draftCreated = true;
        _dirty = true;
      });
    } on ArgumentError catch (error) {
      if (mounted) {
        final message = error.message?.toString().trim();
        setState(
          () => _loadError = message == null || message.isEmpty
              ? '角色参数无效'
              : message,
        );
      }
    }
  }

  Future<void> _save() async {
    final role = await _controller.save();
    if (!mounted) {
      return;
    }
    if (role == null) {
      return; // saveError is rendered inline below the form.
    }
    setState(() => _dirty = false);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已保存')));
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LlmProviderSettingsScreen(space: _space),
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
      // Wait for the rebuilt PopScope (canPop=true) before popping, so the
      // route's pop disposition no longer reports a blocked back gesture.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Navigator.of(context).pop();
        }
      });
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _quickName.dispose();
    _quickBrief.dispose();
    _promptController.dispose();
    _promptFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(conversationRoleEditorControllerProvider(_space));
    final draft = state.draft;
    final showDraft = _draftCreated || draft.roleId != null;
    final loadingRole =
        widget.roleId != null && !showDraft && _loadError == null;

    // Keep the compiled-prompt field in sync when the controller rebuilds it
    // (生成初稿 or 根据上方重新生成), without fighting the user's cursor.
    if (showDraft &&
        !_promptFocus.hasFocus &&
        _promptController.text != draft.directorPrompt) {
      _promptController.text = draft.directorPrompt;
    }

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
              Text(
                draft.name.trim().isNotEmpty
                    ? draft.name.trim()
                    : (widget.roleId == null ? '新建对话角色' : '对话角色'),
                key: const Key('editor-role-title'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              Text(
                _saveStateLabel(state, showDraft),
                key: const Key('editor-save-state'),
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
            ],
          ),
          actions: [
            TextButton(
              key: const Key('editor-save'),
              onPressed: showDraft && !state.saving ? _save : null,
              child: Text(state.saving ? '保存中…' : '保存'),
            ),
          ],
          bottom: TabBar(
            controller: _tabController,
            tabs: const [
              Tab(text: '编辑'),
              Tab(text: '试演'),
            ],
          ),
        ),
        body: SafeArea(
          // Load failures replace both tabs (a failed role load must not look
          // like an empty draft); save failures render as a banner above the
          // tabs so they stay visible from either tab.
          child: _loadError != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.xl),
                    child: Text(
                      _loadError!,
                      textAlign: TextAlign.center,
                      style: AppType.body.copyWith(color: tokens.redText),
                    ),
                  ),
                )
              : Column(
                  children: [
                    const _MimoOnlyRoleNotice(),
                    if (state.saveError != null) _ErrorBanner(state.saveError!),
                    Expanded(
                      child: TabBarView(
                        controller: _tabController,
                        children: [
                          _buildEditTab(state, showDraft, loadingRole),
                          ConversationRoleAuditionView(
                            draftReady: showDraft,
                            running: state.auditionRunning,
                            segments: state.auditionSegments,
                            playingSegmentIndex: state.playingSegmentIndex,
                            error: state.auditionError,
                            onRun: _controller.runAudition,
                            onPlaySegment: _controller.playAuditionSegment,
                            showSettingsAction: state.auditionNeedsSettings,
                            onOpenSettings: _openSettings,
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

  Widget _buildEditTab(
    ConversationRoleEditorState state,
    bool showDraft,
    bool loadingRole,
  ) {
    final tokens = context.tokens;
    if (loadingRole) {
      return const LoadingView(message: '正在加载数据…');
    }
    if (_loadError != null) {
      return Center(
        child: Text(
          _loadError!,
          style: AppType.body.copyWith(color: tokens.redText),
        ),
      );
    }
    if (!showDraft) {
      if (widget.templateId == null) {
        return Center(
          child: Text(
            '缺少角色参数',
            style: AppType.body.copyWith(color: tokens.redText),
          ),
        );
      }
      return _QuickSetupCard(
        nameController: _quickName,
        briefController: _quickBrief,
        showBrief: !_isCustomIdentity,
        templateTitle:
            _template?.title ??
            (widget.templateId == customIdentityTemplateId ? '自定义身份' : ''),
        sourceError: _identitySourceError ?? _styleSourceError,
        onGenerate: _startCreate,
      );
    }

    final draft = state.draft;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('基本信息', style: AppType.headline.copyWith(color: tokens.ink)),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('role-name'),
                initialValue: draft.name,
                maxLength: 40,
                decoration: const InputDecoration(labelText: '角色名称'),
                onChanged: (value) {
                  _controller.setName(value);
                  setState(() => _dirty = true);
                },
              ),
              TextFormField(
                key: const Key('role-tagline'),
                initialValue: draft.tagline,
                maxLength: 80,
                decoration: const InputDecoration(labelText: '一句话简介'),
                onChanged: (value) {
                  _controller.setTagline(value);
                  setState(() => _dirty = true);
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        ConversationRoleVoiceSection(
          key: ValueKey(
            'voice-${draft.roleId ?? 'draft'}-${draft.sourceKind.name}',
          ),
          draft: draft,
          previewing: state.previewing,
          previewSucceeded: state.previewSucceeded,
          previewError: state.previewError,
          onSourceChanged: (kind) {
            _controller.setVoiceSource(kind);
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
              ({required bytes, required mimeType, required fileName}) {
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
          onPreview: _controller.previewVoice,
          showSettingsAction: state.previewNeedsSettings,
          onOpenSettings: _openSettings,
        ),
        const SizedBox(height: AppSpacing.md),
        ConversationRoleDirectorSection(
          fields: draft.directorFields,
          isPromptStale: draft.isDirectorPromptStale,
          onFieldsChanged: (fields) {
            _controller.setDirectorFields(fields);
            setState(() => _dirty = true);
          },
          onRegenerate: () {
            _controller.regenerateDirectorPrompt();
            setState(() => _dirty = true);
          },
        ),
        const SizedBox(height: AppSpacing.md),
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '完整提示词',
                style: AppType.headline.copyWith(color: tokens.ink),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '可直接编辑；根据上方重新生成会覆盖这里的修改。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const Key('director-prompt'),
                controller: _promptController,
                focusNode: _promptFocus,
                minLines: 6,
                maxLines: 12,
                maxLength: 1200,
                decoration: const InputDecoration(
                  alignLabelWithHint: true,
                  hintText: '导演提示词',
                ),
                onChanged: (value) {
                  _controller.setDirectorPrompt(value);
                  setState(() => _dirty = true);
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        FilledButton(
          key: const Key('editor-save-bottom'),
          onPressed: state.saving ? null : _save,
          child: Text(state.saving ? '保存中…' : '保存角色'),
        ),
        const SizedBox(height: AppSpacing.md),
      ],
    );
  }

  String _saveStateLabel(ConversationRoleEditorState state, bool showDraft) {
    if (state.saving) {
      return '保存中…';
    }
    if (!showDraft) {
      return '尚未保存';
    }
    if (_dirty || state.draft.roleId == null) {
      return '有未保存修改';
    }
    return '已保存';
  }
}

class _MimoOnlyRoleNotice extends StatelessWidget {
  const _MimoOnlyRoleNotice();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      key: const Key('conversation-role-editor-mimo-only-notice'),
      width: double.infinity,
      color: tokens.primary.withValues(alpha: 0.06),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: tokens.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              '对话角色仅用于 MiMo。Fish Audio 对话直接使用参考音频，不使用角色。',
              style: AppType.caption.copyWith(color: tokens.inkSoft),
            ),
          ),
        ],
      ),
    );
  }
}

/// A compact red error banner shown above the tab content so it is visible
/// from both tabs (save failures can happen while 试演 is open).
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Material(
      color: tokens.red.withValues(alpha: 0.12),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline, size: 18, color: tokens.red),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                message,
                style: AppType.body.copyWith(color: tokens.redText),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickSetupCard extends StatefulWidget {
  const _QuickSetupCard({
    required this.nameController,
    required this.briefController,
    required this.showBrief,
    required this.templateTitle,
    required this.sourceError,
    required this.onGenerate,
  });

  final TextEditingController nameController;
  final TextEditingController briefController;
  final bool showBrief;
  final String templateTitle;
  final String? sourceError;
  final VoidCallback onGenerate;

  @override
  State<_QuickSetupCard> createState() => _QuickSetupCardState();
}

class _QuickSetupCardState extends State<_QuickSetupCard> {
  bool get _nameIsValid =>
      widget.nameController.text.trim().isNotEmpty &&
      widget.nameController.text.trim().runes.length <=
          conversationRoleNameMaxLength;

  bool get _briefIsValid =>
      !widget.showBrief ||
      widget.briefController.text.trim().runes.length <=
          conversationRoleCreationTextMaxLength;

  bool get _canGenerate =>
      _nameIsValid && _briefIsValid && widget.sourceError == null;

  @override
  void initState() {
    super.initState();
    widget.nameController.addListener(_rebuild);
    widget.briefController.addListener(_rebuild);
  }

  @override
  void dispose() {
    widget.nameController.removeListener(_rebuild);
    widget.briefController.removeListener(_rebuild);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _QuickSetupCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.nameController != widget.nameController) {
      oldWidget.nameController.removeListener(_rebuild);
      widget.nameController.addListener(_rebuild);
    }
    if (oldWidget.briefController != widget.briefController) {
      oldWidget.briefController.removeListener(_rebuild);
      widget.briefController.addListener(_rebuild);
    }
  }

  void _rebuild() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final nameController = widget.nameController;
    final briefController = widget.briefController;
    final templateTitle = widget.templateTitle;
    final sourceError = widget.sourceError;
    final onGenerate = widget.onGenerate;
    final tokens = context.tokens;
    final nameTooLong =
        nameController.text.trim().runes.length > conversationRoleNameMaxLength;
    final briefTooLong =
        briefController.text.trim().runes.length >
        conversationRoleCreationTextMaxLength;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('快速开始', style: AppType.headline.copyWith(color: tokens.ink)),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '从「$templateTitle」模板开始，先生成一份可编辑的初稿。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const Key('role-quick-name'),
                controller: nameController,
                maxLength: conversationRoleNameMaxLength,
                maxLengthEnforcement: MaxLengthEnforcement.none,
                decoration: InputDecoration(
                  labelText: '角色名称',
                  errorText: nameTooLong ? '角色名称不能超过 40 个字' : null,
                ),
              ),
              if (widget.showBrief) ...[
                const SizedBox(height: AppSpacing.md),
                TextField(
                  key: const Key('role-brief'),
                  controller: briefController,
                  minLines: 2,
                  maxLines: 4,
                  maxLength: conversationRoleCreationTextMaxLength,
                  maxLengthEnforcement: MaxLengthEnforcement.none,
                  decoration: InputDecoration(
                    labelText: '你想和谁聊？',
                    alignLabelWithHint: true,
                    errorText: briefTooLong ? '身份补充不能超过 300 个字' : null,
                  ),
                ),
              ],
              if (sourceError != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  sourceError,
                  key: const Key('role-quick-source-error'),
                  style: AppType.caption.copyWith(color: tokens.redText),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              FilledButton(
                key: const Key('role-quick-generate'),
                onPressed: _canGenerate ? onGenerate : null,
                child: const Text('生成初稿'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
