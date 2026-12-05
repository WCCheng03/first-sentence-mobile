import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme.dart';
import '../../../core/ui/app_card.dart';
import '../../../core/ui/state_views.dart';
import '../application/conversation_role_editor_controller.dart';
import '../application/local_ai_providers.dart';
import '../domain/conversation_role.dart';
import '../domain/conversation_role_prompt_composer.dart';
import '../domain/conversation_style.dart';
import '../domain/space_id.dart';
import 'llm_provider_settings_screen.dart';
import 'widgets/conversation_role_audition_view.dart';
import 'widgets/conversation_role_progressive_section.dart';
import 'widgets/conversation_role_settings_section.dart';

/// Whether the advanced role settings still match the selected built-in
/// identity and style templates.
extension ConversationRoleEditorStateRoleSettings
    on ConversationRoleEditorState {
  bool get roleSettingsInherited {
    final draft = this.draft;
    final templateId = draft.templateId.trim();
    final fields = draft.directorFields;
    final styleId = fields.stylePresetId.trim();
    if (templateId == customIdentityTemplateId ||
        conversationRoleTemplateById(templateId) == null ||
        styleId == customStyleTemplateId ||
        conversationStyleTemplateById(styleId) == null) {
      return false;
    }

    try {
      final inheritedFields = const RolePromptComposer()
          .composeDraft(templateId: templateId, styleId: styleId, brief: '')
          .directorFields;
      return fields == inheritedFields;
    } on ArgumentError {
      return false;
    }
  }

  String get roleSettingsSummary {
    if (!roleSettingsInherited) {
      return '已自定义';
    }
    final draft = this.draft;
    final template = conversationRoleTemplateById(draft.templateId)!;
    final style = conversationStyleTemplateById(
      draft.directorFields.stylePresetId,
    )!;
    return '已继承「${template.title}」与「${style.title}」';
  }
}

/// Editor for one text-only conversation role. The edit tab contains basic
/// information, text-role style fields, and the compiled prompt; the audition
/// tab exercises that text role. Existing roles load by roleId. New templates
/// compose an editable draft immediately, while every legacy creation route
/// parameter remains accepted. A new role opens on edit unless tab=audition was
/// explicitly requested.
class ConversationRoleEditorScreen extends ConsumerStatefulWidget {
  const ConversationRoleEditorScreen({
    super.key,
    this.space,
    this.roleId,
    this.templateId,
    this.styleId,
    this.name,
    this.tagline,
    this.brief,
    this.customIdentity,
    this.customStyle,
    this.styleFieldsJson,
    this.startInAudition = false,
    this.returnRoleId = false,
  });

  final SpaceId? space;
  final String? roleId;
  final String? templateId;
  final String? styleId;
  final String? name;
  final String? tagline;
  final String? brief;
  final String? customIdentity;
  final String? customStyle;
  final String? styleFieldsJson;
  final bool startInAudition;
  final bool returnRoleId;

  @override
  ConsumerState<ConversationRoleEditorScreen> createState() =>
      _ConversationRoleEditorScreenState();
}

class _ConversationRoleEditorScreenState
    extends ConsumerState<ConversationRoleEditorScreen>
    with TickerProviderStateMixin {
  late final SpaceId _space;
  late final TabController _tabController;
  late final TextEditingController _taglineController = TextEditingController();
  late final TextEditingController _promptController = TextEditingController();
  final FocusNode _identityFocus = FocusNode();
  final FocusNode _expressionFocus = FocusNode();
  final FocusNode _promptFocus = FocusNode();
  DirectorFields? _initialStyleFields;

  bool _draftCreated = false;
  bool _dirty = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _space = widget.space ?? ref.read(spaceIdProvider);
    _initialStyleFields = _decodeStyleFields(widget.styleFieldsJson);
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.startInAudition ? 1 : 0,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (widget.roleId != null) {
        _loadRole(widget.roleId!);
      } else if (_templateUnavailable) {
        setState(() => _loadError = '模板不可用');
      } else {
        _startCreate();
      }
    });
  }

  DirectorFields? _decodeStyleFields(String? value) {
    if (value == null || value.trim().isEmpty) {
      return null;
    }
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map<String, dynamic>) {
        return DirectorFields.fromJson(decoded);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  bool get _isCustomIdentity =>
      widget.templateId?.trim() == customIdentityTemplateId;

  bool get _templateUnavailable {
    if (widget.roleId != null) {
      return false;
    }
    final templateId = widget.templateId?.trim() ?? '';
    return templateId != customIdentityTemplateId &&
        conversationRoleTemplateById(templateId) == null;
  }

  String get _newDraftName {
    final passedName = widget.name?.trim() ?? '';
    if (passedName.isNotEmpty) {
      return passedName;
    }
    return conversationRoleTemplateById(widget.templateId?.trim() ?? '')
            ?.title ??
        '';
  }

  String? get _creationStyleId {
    final styleId = widget.styleId?.trim() ?? '';
    return styleId.isEmpty ? null : styleId;
  }

  ConversationRoleEditorController get _controller =>
      ref.read(conversationRoleEditorControllerProvider(_space).notifier);

  Future<void> _loadRole(String roleId) async {
    try {
      await _controller.loadRole(roleId);
      if (!mounted) {
        return;
      }
      _taglineController.text = ref
          .read(conversationRoleEditorControllerProvider(_space))
          .draft
          .tagline;
    } on Object {
      if (mounted) {
        setState(() => _loadError = '未找到该对话角色');
      }
    }
  }

  Future<void> _startCreate() async {
    final templateId = widget.templateId?.trim() ?? '';
    if (_templateUnavailable) {
      if (mounted) {
        setState(() => _loadError = '模板不可用');
      }
      return;
    }
    try {
      await _controller.startCreate(
        templateId: templateId,
        styleId: _creationStyleId,
        name: _newDraftName,
        tagline: widget.tagline,
        brief: widget.brief?.trim() ?? '',
        customIdentity: _isCustomIdentity
            ? widget.customIdentity?.trim() ?? ''
            : '',
        customStyle: _creationStyleId == customStyleTemplateId
            ? widget.customStyle?.trim() ?? ''
            : '',
        styleFields: _initialStyleFields,
      );
      if (!mounted) {
        return;
      }
      _taglineController.text = ref
          .read(conversationRoleEditorControllerProvider(_space))
          .draft
          .tagline;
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
    final wasNew =
        ref
            .read(conversationRoleEditorControllerProvider(_space))
            .draft
            .roleId ==
        null;
    final role = await _controller.save();
    if (!mounted) {
      return;
    }
    if (role == null) {
      return; // saveError is rendered inline below the form.
    }
    setState(() => _dirty = false);
    if (widget.returnRoleId && wasNew) {
      Navigator.of(context).pop(role.id);
      return;
    }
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
    _taglineController.dispose();
    _promptController.dispose();
    _identityFocus.dispose();
    _expressionFocus.dispose();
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
    // (根据上方重新生成), without fighting the user's cursor.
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
              ? _EditorError(
                  message: _loadError!,
                  showReturnToLibrary: _templateUnavailable,
                )
              : Column(
                  children: [
                    if (state.saveError != null) _ErrorBanner(state.saveError!),
                    Expanded(
                      child: TabBarView(
                        controller: _tabController,
                        children: [
                          _buildEditTab(state, showDraft, loadingRole),
                          ConversationRoleAuditionView(
                            draftReady: showDraft,
                            running: state.auditionRunning,
                            text: state.auditionText,
                            error: state.auditionError,
                            onRun: _controller.runAudition,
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
    if (!showDraft) {
      return const LoadingView(message: '正在生成草稿…');
    }

    final draft = state.draft;
    final template = conversationRoleTemplateById(draft.templateId);
    final templateTitle =
        template?.title ??
        (draft.templateId == customIdentityTemplateId ? '自定义身份' : '自定义角色');
    final style = conversationStyleTemplateById(
      draft.directorFields.stylePresetId,
    );
    final styleTitle = style?.title ?? '自定义风格';
    final nameError = state.showValidationErrors
        ? state.errorFor(ConversationRoleField.name)
        : null;
    final taglineError = state.showValidationErrors
        ? state.errorFor(ConversationRoleField.tagline)
        : null;
    final identityError = state.showValidationErrors
        ? state.errorFor(ConversationRoleField.identity)
        : null;
    final expressionStyleError = state.showValidationErrors
        ? state.errorFor(ConversationRoleField.expressionStyle)
        : null;
    final promptError = state.showValidationErrors
        ? state.errorFor(ConversationRoleField.directorPrompt)
        : null;

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('基本信息', style: AppType.headline.copyWith(color: tokens.ink)),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '基于「$templateTitle」创建',
                key: const Key('role-template-origin'),
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                key: const Key('role-name'),
                initialValue: draft.name,
                maxLength: 40,
                decoration: InputDecoration(
                  labelText: '角色名称（必填）',
                  errorText: nameError,
                ),
                onChanged: (value) {
                  _controller.setName(value);
                  setState(() => _dirty = true);
                },
              ),
              TextFormField(
                key: const Key('role-tagline'),
                controller: _taglineController,
                maxLength: 80,
                decoration: InputDecoration(
                  labelText: '一句话简介（选填）',
                  errorText: taglineError,
                ),
                onChanged: (value) {
                  _controller.setTagline(value);
                  setState(() => _dirty = true);
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        ConversationRoleProgressiveSection(
          tileKey: const Key('role-settings-tile'),
          title: '角色设定',
          summary: state.roleSettingsSummary,
          initiallyExpanded: !state.roleSettingsInherited,
          children: [
            ConversationRoleSettingsSection(
              fields: draft.directorFields,
              inherited: state.roleSettingsInherited,
              templateTitle: templateTitle,
              styleTitle: styleTitle,
              identityFocusNode: _identityFocus,
              expressionFocusNode: _expressionFocus,
              identityError: identityError,
              expressionStyleError: expressionStyleError,
              onChanged: (fields) {
                _controller.setDirectorFields(fields);
                setState(() => _dirty = true);
              },
            ),
          ],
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
                '可直接编辑；根据角色设定重新生成会覆盖这里的修改。',
                style: AppType.caption.copyWith(color: tokens.inkSoft),
              ),
              if (draft.isDirectorPromptStale) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  '导演字段已修改，可重新生成完整提示词',
                  style: AppType.caption.copyWith(color: tokens.amberText),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              OutlinedButton.icon(
                key: const Key('director-regenerate'),
                onPressed: () {
                  _controller.regenerateDirectorPrompt();
                  setState(() => _dirty = true);
                },
                icon: const Icon(Icons.refresh),
                label: const Text('根据上方重新生成'),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                key: const Key('director-prompt'),
                controller: _promptController,
                focusNode: _promptFocus,
                minLines: 6,
                maxLines: 12,
                maxLength: 1200,
                decoration: InputDecoration(
                  alignLabelWithHint: true,
                  hintText: '导演提示词',
                  errorText: promptError,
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

class _EditorError extends StatelessWidget {
  const _EditorError({
    required this.message,
    required this.showReturnToLibrary,
  });

  final String message;
  final bool showReturnToLibrary;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: AppType.body.copyWith(color: tokens.redText),
            ),
            if (showReturnToLibrary) ...[
              const SizedBox(height: AppSpacing.md),
              OutlinedButton(
                onPressed: () => context.go('/local-ai/conversation-roles'),
                child: const Text('返回角色库'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
