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
import 'widgets/conversation_role_prompt_section.dart';
import 'widgets/conversation_role_settings_section.dart';

/// Route notifications used to resume a pending editor pop after a covering
/// dialog or page closes.
final RouteObserver<ModalRoute<dynamic>> conversationRoleEditorRouteObserver =
    RouteObserver<ModalRoute<dynamic>>();

/// Whether the advanced role settings still match the selected built-in
/// identity and style templates.
extension ConversationRoleEditorStateRoleSettings
    on ConversationRoleEditorState {
  bool get roleSettingsInherited {
    final draft = this.draft;
    final templateId = draft.templateId.trim();
    final fields = draft.directorFields;
    final styleId = fields.stylePresetId.trim();
    final template = conversationRoleTemplateById(templateId);
    if (templateId == customIdentityTemplateId ||
        template == null ||
        styleId == customStyleTemplateId ||
        styleId != template.defaultStyleId) {
      return false;
    }

    try {
      final inheritedFields = const RolePromptComposer()
          .composeDraft(
            templateId: templateId,
            styleId: template.defaultStyleId,
            brief: '',
          )
          .directorFields;
      return fields == inheritedFields;
    } on ArgumentError {
      return false;
    }
  }

  String get roleSettingsSummary {
    final draft = this.draft;
    final templateId = draft.templateId.trim();
    if (templateId != customIdentityTemplateId &&
        templateId.isNotEmpty &&
        conversationRoleTemplateById(templateId) == null) {
      return '原模板不可用';
    }
    if (!roleSettingsInherited) {
      return '已自定义';
    }
    final template = conversationRoleTemplateById(templateId)!;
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
    with TickerProviderStateMixin, RouteAware {
  late final SpaceId _space;
  late final TabController _tabController;
  late final TextEditingController _taglineController = TextEditingController();
  final FocusNode _nameFocus = FocusNode();
  final FocusNode _taglineFocus = FocusNode();
  final FocusNode _identityFocus = FocusNode();
  final FocusNode _expressionFocus = FocusNode();
  final FocusNode _promptFocus = FocusNode();

  // The task interface requires the legacy controller name.
  // ignore: deprecated_member_use
  final ExpansionTileController _settingsSectionController =
      // ignore: deprecated_member_use
      ExpansionTileController();
  // ignore: deprecated_member_use
  final ExpansionTileController _promptSectionController =
      // ignore: deprecated_member_use
      ExpansionTileController();
  DirectorFields? _initialStyleFields;

  bool _draftCreated = false;
  bool _allowDiscardPop = false;
  bool _hasPendingPop = false;
  bool _pendingPopAllowDirty = false;
  bool _popAttemptScheduled = false;
  String? _pendingPopResult;
  ModalRoute<dynamic>? _subscribedRoute;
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (identical(route, _subscribedRoute)) {
      return;
    }
    conversationRoleEditorRouteObserver.unsubscribe(this);
    _subscribedRoute = route;
    if (route != null) {
      conversationRoleEditorRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPopNext() {
    _schedulePendingPopAttempt();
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
    return widget.name?.trim() ?? '';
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
      setState(() => _draftCreated = true);
      _focusNewCustomIdentityIfNeeded();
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

  void _focusNewCustomIdentityIfNeeded() {
    if (widget.roleId != null ||
        !_isCustomIdentity ||
        _tabController.index != 0) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        return;
      }
      final targetContext = _identityFocus.context;
      if (targetContext == null || !targetContext.mounted) {
        return;
      }
      await Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
        alignment: 0.12,
      );
      if (mounted && targetContext.mounted) {
        _identityFocus.requestFocus();
      }
    });
  }

  Future<void> _save() async {
    final initialState = ref.read(
      conversationRoleEditorControllerProvider(_space),
    );
    if (initialState.saving) {
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final wasNew = initialState.draft.roleId == null;
    final role = await _controller.save();
    if (!mounted) {
      return;
    }
    if (role == null) {
      final failedState = ref.read(
        conversationRoleEditorControllerProvider(_space),
      );
      if (failedState.saveFailure == ConversationRoleSaveFailure.validation) {
        _revealFirstValidationError(failedState);
      }
      return; // Persistence errors stay in the banner on the current tab.
    }
    if (!wasNew) {
      return;
    }

    // New roles always leave after a successful save. The pop is scoped to the
    // editor route, so a covering dialog is never mistaken for this screen.
    _popEditorRouteIfCurrent(result: widget.returnRoleId ? role.id : null);
  }

  void _popEditorRouteIfCurrent({String? result, bool allowDirty = false}) {
    if (ModalRoute.of(context) == null) {
      return;
    }
    _hasPendingPop = true;
    _pendingPopResult = result;
    _pendingPopAllowDirty = allowDirty;
    if (allowDirty) {
      setState(() => _allowDiscardPop = true);
    }
    _schedulePendingPopAttempt();
  }

  void _schedulePendingPopAttempt() {
    if (!_hasPendingPop || _popAttemptScheduled) {
      return;
    }
    _popAttemptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _popAttemptScheduled = false;
      _tryPopEditorRoute();
    });
  }

  void _tryPopEditorRoute() {
    if (!mounted || !_hasPendingPop) {
      return;
    }
    final editorRoute = ModalRoute.of(context);
    if (editorRoute == null || !editorRoute.isCurrent) {
      return;
    }
    if (!_pendingPopAllowDirty) {
      final editorState = ref.read(
        conversationRoleEditorControllerProvider(_space),
      );
      if (editorState.saving || editorState.isDirty) {
        return;
      }
    }

    _hasPendingPop = false;
    final result = _pendingPopResult;
    _pendingPopResult = null;
    if (result == null) {
      Navigator.of(context).pop();
    } else {
      Navigator.of(context).pop(result);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _allowDiscardPop) {
        setState(() => _allowDiscardPop = false);
      }
    });
  }

  void _revealFirstValidationError(ConversationRoleEditorState state) {
    FocusNode? target;
    var expandSettings = false;
    var expandPrompt = false;

    if (state.errorFor(ConversationRoleField.name) != null) {
      target = _nameFocus;
    } else if (state.errorFor(ConversationRoleField.tagline) != null) {
      target = _taglineFocus;
    } else if (state.errorFor(ConversationRoleField.identity) != null) {
      target = _identityFocus;
      expandSettings = true;
    } else if (state.errorFor(ConversationRoleField.expressionStyle) != null) {
      target = _expressionFocus;
      expandSettings = true;
    } else if (state.errorFor(ConversationRoleField.advancedSettings) != null) {
      expandSettings = true;
    } else if (state.errorFor(ConversationRoleField.directorPrompt) != null) {
      target = _promptFocus;
      expandPrompt = true;
    }

    _tabController.index = 0;
    if (target == null && !expandSettings && !expandPrompt) {
      return;
    }
    final focusTarget = target;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (expandSettings) {
        _settingsSectionController.expand();
      }
      if (expandPrompt) {
        _promptSectionController.expand();
      }

      if (focusTarget == null) {
        return;
      }

      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) {
          return;
        }
        final targetContext = focusTarget.context;
        if (targetContext == null || !targetContext.mounted) {
          return;
        }
        await Scrollable.ensureVisible(
          targetContext,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
          alignment: 0.12,
        );
        if (!mounted || !targetContext.mounted) {
          return;
        }
        focusTarget.requestFocus();
      });
    });
  }

  String? _auditionDisabledReason(ConversationRoleEditorState state) {
    if (state.validationIssues.isEmpty) {
      return null;
    }

    final draft = state.draft;
    final fields = draft.directorFields;
    final missing = <String>[
      if (draft.name.trim().isEmpty) '角色名称',
      if (fields.identity.trim().isEmpty) '身份',
      if (fields.stylePresetId.trim() == customStyleTemplateId &&
          fields.expressionStyle.trim().isEmpty)
        '表达方式',
      if (draft.directorPrompt.trim().isEmpty) '完整提示词',
    ];

    if (missing.isEmpty) {
      return state.validationIssues.first.message;
    }
    if (missing.length == 1) {
      return '填写${missing.single}后再试演';
    }
    return '填写${missing.take(missing.length - 1).join('、')}和${missing.last}后再试演';
  }

  Future<void> _regeneratePrompt() async {
    final draft = ref
        .read(conversationRoleEditorControllerProvider(_space))
        .draft;
    if (draft.isDirectorManuallyEdited) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('重新生成完整提示词？'),
          content: const Text('这会覆盖当前手动修改，且无法撤销。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('prompt-regenerate-confirm'),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('确认重新生成'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) {
        return;
      }
    }

    _promptFocus.unfocus();
    _controller.regenerateDirectorPrompt();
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
      _popEditorRouteIfCurrent(allowDirty: true);
    }
  }

  @override
  void dispose() {
    conversationRoleEditorRouteObserver.unsubscribe(this);
    _tabController.dispose();
    _taglineController.dispose();
    _nameFocus.dispose();
    _taglineFocus.dispose();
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

    return PopScope(
      canPop: !state.saving && (_allowDiscardPop || !state.isDirty),
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || state.saving || _allowDiscardPop || !state.isDirty) {
          return;
        }
        _confirmLeave();
      },
      child: AbsorbPointer(
        key: const Key('editor-saving-barrier'),
        absorbing: state.saving,
        child: ExcludeFocus(
          excluding: state.saving,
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
                        if (state.saveError != null &&
                            state.saveFailure !=
                                ConversationRoleSaveFailure.validation)
                          _ErrorBanner(state.saveError!),
                        Expanded(
                          child: TabBarView(
                            controller: _tabController,
                            children: [
                              _buildEditTab(state, showDraft, loadingRole),
                              ConversationRoleAuditionView(
                                disabledReason: showDraft
                                    ? _auditionDisabledReason(state)
                                    : '正在准备角色草稿…',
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
    final retiredTemplate =
        template == null && draft.templateId != customIdentityTemplateId;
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
    final settingsError = state.showValidationErrors
        ? state.errorFor(ConversationRoleField.advancedSettings)
        : null;
    final promptError = state.showValidationErrors
        ? state.errorFor(ConversationRoleField.directorPrompt)
        : null;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '基本信息',
                  style: AppType.headline.copyWith(color: tokens.ink),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  retiredTemplate ? '原模板不可用' : '基于「$templateTitle」创建',
                  key: const Key('role-template-origin'),
                  style: AppType.caption.copyWith(
                    color: retiredTemplate ? tokens.redText : tokens.inkSoft,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                TextFormField(
                  key: const Key('role-name'),
                  initialValue: draft.name,
                  focusNode: _nameFocus,
                  maxLength: ConversationRoleLimits.nameRunes,
                  decoration: InputDecoration(
                    labelText: '角色名称（必填）',
                    errorText: nameError,
                  ),
                  onChanged: _controller.setName,
                ),
                TextFormField(
                  key: const Key('role-tagline'),
                  controller: _taglineController,
                  focusNode: _taglineFocus,
                  maxLength: ConversationRoleLimits.taglineRunes,
                  decoration: InputDecoration(
                    labelText: '一句话简介（选填）',
                    errorText: taglineError,
                  ),
                  onChanged: _controller.setTagline,
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          ConversationRoleProgressiveSection(
            tileKey: const Key('role-settings-tile'),
            title: '角色设定',
            summary: state.roleSettingsSummary,
            controller: _settingsSectionController,
            initiallyExpanded: widget.roleId == null && _isCustomIdentity,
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
                settingsError: settingsError,
                onChanged: _controller.setDirectorFields,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          ConversationRolePromptSection(
            prompt: draft.directorPrompt,
            manuallyEdited: draft.isDirectorManuallyEdited,
            stale: draft.isDirectorPromptStale,
            error: promptError,
            onChanged: _controller.setDirectorPrompt,
            onRegenerate: _regeneratePrompt,
            focusNode: _promptFocus,
            controller: _promptSectionController,
          ),
          const SizedBox(height: AppSpacing.xl),
          FilledButton(
            key: const Key('editor-save-bottom'),
            onPressed: state.saving ? null : _save,
            child: Text(state.saving ? '保存中…' : '保存角色'),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
      ),
    );
  }

  String _saveStateLabel(ConversationRoleEditorState state, bool showDraft) {
    if (state.saving) {
      return '保存中…';
    }
    if (!showDraft) {
      return '尚未保存';
    }
    if (state.isDirty) {
      return '有未保存修改';
    }
    if (state.draft.roleId == null) {
      return '尚未保存';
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
