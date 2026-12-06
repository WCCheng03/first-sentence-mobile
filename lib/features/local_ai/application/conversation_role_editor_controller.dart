import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/conversation_role_repository.dart' as role_repo;
import '../domain/conversation_role.dart';
import '../domain/conversation_role_prompt_composer.dart';
import '../domain/conversation_style.dart';
import '../domain/llm_provider_models.dart';
import '../domain/space_id.dart';
import 'conversation_role_audition_service.dart';

/// Editable fields in their visual and validation order.
enum ConversationRoleField {
  name,
  tagline,
  identity,
  expressionStyle,
  advancedSettings,
  directorPrompt,
}

/// One blocking validation message attached to an editable field.
class ConversationRoleValidationIssue {
  const ConversationRoleValidationIssue({
    required this.field,
    required this.message,
  });

  final ConversationRoleField field;
  final String message;
}

/// Whether a failed save was blocked locally or by persistence.
enum ConversationRoleSaveFailure { validation, persistence }

/// One editable conversation-role draft containing only text-role state.
class ConversationRoleDraft {
  const ConversationRoleDraft({
    this.roleId,
    this.templateId = '',
    this.name = '',
    this.tagline = '',
    this.directorPrompt = '',
    this.directorFields = const DirectorFields(identity: ''),
    this.isDirectorManuallyEdited = false,
    this.isDirectorPromptStale = false,
  });

  /// Null while the draft has never been saved.
  final String? roleId;
  final String templateId;
  final String name;
  final String tagline;
  final String directorPrompt;
  final DirectorFields directorFields;

  /// True once [ConversationRoleEditorController.setDirectorPrompt] was used.
  final bool isDirectorManuallyEdited;

  /// True when guided fields changed after the compiled prompt was built.
  final bool isDirectorPromptStale;

  /// Compares persisted content while ignoring derived prompt-state flags.
  bool hasSameContentAs(ConversationRoleDraft other) {
    return templateId == other.templateId &&
        name == other.name &&
        tagline == other.tagline &&
        directorPrompt == other.directorPrompt &&
        directorFields == other.directorFields;
  }

  ConversationRoleDraft copyWith({
    String? roleId,
    String? templateId,
    String? name,
    String? tagline,
    String? directorPrompt,
    DirectorFields? directorFields,
    bool? isDirectorManuallyEdited,
    bool? isDirectorPromptStale,
  }) {
    return ConversationRoleDraft(
      roleId: roleId ?? this.roleId,
      templateId: templateId ?? this.templateId,
      name: name ?? this.name,
      tagline: tagline ?? this.tagline,
      directorPrompt: directorPrompt ?? this.directorPrompt,
      directorFields: directorFields ?? this.directorFields,
      isDirectorManuallyEdited:
          isDirectorManuallyEdited ?? this.isDirectorManuallyEdited,
      isDirectorPromptStale:
          isDirectorPromptStale ?? this.isDirectorPromptStale,
    );
  }
}

class ConversationRoleEditorState {
  const ConversationRoleEditorState({
    this.draft = const ConversationRoleDraft(),
    this.saving = false,
    this.auditionRunning = false,
    this.auditionText,
    this.saveError,
    this.auditionError,
    this.auditionFailureKind,
    this.validationIssues = const [],
    this.showValidationErrors = false,
    this.saveFailure,
    this.isDirty = false,
  });

  final ConversationRoleDraft draft;
  final bool saving;
  final bool auditionRunning;
  final String? auditionText;
  final String? saveError;
  final String? auditionError;
  final LlmFailureKind? auditionFailureKind;
  final List<ConversationRoleValidationIssue> validationIssues;
  final bool showValidationErrors;
  final ConversationRoleSaveFailure? saveFailure;
  final bool isDirty;

  bool get auditionNeedsSettings =>
      auditionFailureKind == LlmFailureKind.configuration ||
      auditionFailureKind == LlmFailureKind.unauthorized;

  String? errorFor(ConversationRoleField field) {
    for (final issue in validationIssues) {
      if (issue.field == field) {
        return issue.message;
      }
    }
    return null;
  }

  ConversationRoleEditorState copyWith({
    ConversationRoleDraft? draft,
    bool? saving,
    bool? auditionRunning,
    String? auditionText,
    bool clearAuditionText = false,
    String? saveError,
    String? auditionError,
    LlmFailureKind? auditionFailureKind,
    List<ConversationRoleValidationIssue>? validationIssues,
    bool? showValidationErrors,
    ConversationRoleSaveFailure? saveFailure,
    bool? isDirty,
  }) {
    return ConversationRoleEditorState(
      draft: draft ?? this.draft,
      saving: saving ?? this.saving,
      auditionRunning: auditionRunning ?? this.auditionRunning,
      auditionText: clearAuditionText
          ? null
          : (auditionText ?? this.auditionText),
      saveError: saveError,
      auditionError: auditionError,
      auditionFailureKind: auditionFailureKind,
      validationIssues: validationIssues ?? this.validationIssues,
      showValidationErrors: showValidationErrors ?? this.showValidationErrors,
      saveFailure: saveFailure,
      isDirty: isDirty ?? this.isDirty,
    );
  }
}

/// Edits and persists one text-only conversation role.
class ConversationRoleEditorController
    extends StateNotifier<ConversationRoleEditorState> {
  ConversationRoleEditorController({
    required this.space,
    required this._repository,
    required ConversationRoleAuditionService auditionService,
    this._composer = const RolePromptComposer(),
  }) : _audition = auditionService,
       super(const ConversationRoleEditorState());

  final SpaceId space;
  final role_repo.ConversationRoleRepository _repository;
  final ConversationRoleAuditionService _audition;
  final RolePromptComposer _composer;

  bool _disposed = false;
  int _generation = 0;
  ConversationRoleDraft? _baselineDraft;

  Future<void> startCreate({
    required String templateId,
    String? styleId,
    String? name,
    String? tagline,
    String brief = '',
    String customIdentity = '',
    String customStyle = '',
    DirectorFields? styleFields,
  }) async {
    final trimmedName = name?.trim() ?? '';
    final composed = _composer.composeDraft(
      templateId: templateId,
      styleId: styleId,
      name: trimmedName,
      tagline: tagline,
      brief: brief,
      customIdentity: customIdentity,
      customStyle: customStyle,
    );
    final fields = _mergeInitialStyleFields(
      composed: composed.directorFields,
      initial: styleFields,
      styleId: composed.directorFields.stylePresetId,
    );
    final draft = ConversationRoleDraft(
      templateId: templateId,
      name: trimmedName,
      tagline: composed.tagline,
      directorPrompt: _composeDirectorPrompt(name: trimmedName, fields: fields),
      directorFields: fields,
    );
    _generation++;
    _baselineDraft = draft;
    state = ConversationRoleEditorState(
      draft: draft,
      validationIssues: _validationIssues(draft),
    );
  }

  String _composeDirectorPrompt({
    required String name,
    required DirectorFields fields,
  }) {
    return _composer.buildDirectorPrompt(name: name, fields: fields);
  }

  DirectorFields _mergeInitialStyleFields({
    required DirectorFields composed,
    required DirectorFields? initial,
    required String styleId,
  }) {
    if (initial == null) {
      return composed;
    }
    return DirectorFields(
      identity: composed.identity,
      stylePresetId: initial.stylePresetId.trim().isEmpty
          ? styleId
          : initial.stylePresetId.trim(),
      expressionStyle: initial.expressionStyle,
      relationship: initial.relationship,
      personality: initial.personality,
      tone: initial.tone,
      responseLength: initial.responseLength,
      initiative: initial.initiative,
      followUp: initial.followUp,
      humor: initial.humor,
      correction: initial.correction,
      correctionNote: initial.correctionNote,
      boundaries: initial.boundaries,
      speechHabits: composed.speechHabits,
      performance: composed.performance,
      languagePractice: composed.languagePractice,
      conversationStyle: composed.conversationStyle,
      userBrief: composed.userBrief,
    );
  }

  /// Loads an existing role for editing. Existing sessions keep snapshots.
  Future<void> loadRole(String roleId) async {
    if (_disposed) {
      return;
    }
    final generation = ++_generation;
    final ConversationRole? role;
    try {
      role = await _repository.getRole(space, roleId);
    } catch (_) {
      if (_disposed || generation != _generation) {
        return;
      }
      rethrow;
    }
    if (_disposed || generation != _generation) {
      return;
    }
    if (role == null) {
      throw ArgumentError.value(roleId, 'roleId', 'role not found');
    }
    final generatedPrompt = _composeDirectorPrompt(
      name: role.name,
      fields: role.directorFields,
    );
    final draft = ConversationRoleDraft(
      roleId: role.id,
      templateId: role.templateId,
      name: role.name,
      tagline: role.tagline,
      directorPrompt: role.directorPrompt,
      directorFields: role.directorFields,
      isDirectorManuallyEdited: generatedPrompt != role.directorPrompt,
    );
    _baselineDraft = draft;
    state = ConversationRoleEditorState(
      draft: draft,
      validationIssues: _validationIssues(draft),
    );
  }

  void setName(String name) {
    final draft = state.draft;
    final trimmedName = name.trim();
    final generatedPrompt = _composeDirectorPrompt(
      name: trimmedName,
      fields: draft.directorFields,
    );
    _applyDraft(
      draft.copyWith(
        name: trimmedName,
        directorPrompt: draft.isDirectorManuallyEdited
            ? draft.directorPrompt
            : generatedPrompt,
        isDirectorPromptStale:
            draft.isDirectorManuallyEdited &&
            draft.directorPrompt != generatedPrompt,
      ),
    );
  }

  void setTagline(String tagline) {
    _applyDraft(state.draft.copyWith(tagline: tagline.trim()));
  }

  void setDirectorFields(DirectorFields fields) {
    final draft = state.draft;
    final generatedPrompt = _composeDirectorPrompt(
      name: draft.name,
      fields: fields,
    );
    _applyDraft(
      draft.copyWith(
        directorFields: fields,
        directorPrompt: draft.isDirectorManuallyEdited
            ? draft.directorPrompt
            : generatedPrompt,
        isDirectorPromptStale:
            draft.isDirectorManuallyEdited &&
            draft.directorPrompt != generatedPrompt,
      ),
    );
  }

  void setDirectorPrompt(String prompt) {
    final draft = state.draft;
    final generatedPrompt = _composeDirectorPrompt(
      name: draft.name,
      fields: draft.directorFields,
    );
    final manuallyEdited = prompt != generatedPrompt;
    _applyDraft(
      draft.copyWith(
        directorPrompt: prompt,
        isDirectorManuallyEdited: manuallyEdited,
        isDirectorPromptStale: manuallyEdited,
      ),
    );
  }

  void regenerateDirectorPrompt() {
    _applyDraft(
      state.draft.copyWith(
        directorPrompt: _composeDirectorPrompt(
          name: state.draft.name,
          fields: state.draft.directorFields,
        ),
        isDirectorManuallyEdited: false,
        isDirectorPromptStale: false,
      ),
    );
  }

  void _applyDraft(ConversationRoleDraft draft) {
    state = state.copyWith(
      draft: draft,
      validationIssues: _validationIssues(draft),
      isDirty: _isDirty(draft),
      saveError: null,
    );
  }

  bool _isDirty(ConversationRoleDraft draft) {
    final baseline = _baselineDraft;
    return baseline != null && !draft.hasSameContentAs(baseline);
  }

  ConversationRoleDraft _refreshAutomaticPrompt(ConversationRoleDraft draft) {
    if (draft.isDirectorManuallyEdited) {
      return draft;
    }
    return draft.copyWith(
      directorPrompt: _composeDirectorPrompt(
        name: draft.name,
        fields: draft.directorFields,
      ),
      isDirectorPromptStale: false,
    );
  }

  /// Runs a text-only audition for the current draft snapshot.
  Future<void> runAudition(String userText) async {
    if (_disposed ||
        state.auditionRunning ||
        state.validationIssues.isNotEmpty) {
      return;
    }
    final draft = state.draft;
    final snapshot = ConversationRoleSnapshot(
      roleId: draft.roleId ?? 'draft',
      name: draft.name.trim().isEmpty ? '试演角色' : draft.name.trim(),
      tagline: draft.tagline.trim(),
      directorPrompt: draft.directorPrompt.trim(),
      templateId: draft.templateId,
      revision: 1,
    );
    final generation = _generation;
    state = state.copyWith(
      auditionRunning: true,
      clearAuditionText: true,
      auditionError: null,
      auditionFailureKind: null,
    );
    try {
      final text = await _audition.run(
        space: space,
        role: snapshot,
        userText: userText,
      );
      if (_disposed || generation != _generation) {
        return;
      }
      if (text.isEmpty) {
        state = state.copyWith(
          auditionRunning: false,
          clearAuditionText: true,
          auditionError: '试演没有返回内容',
        );
        return;
      }
      state = state.copyWith(
        auditionRunning: false,
        auditionText: text,
        auditionError: null,
        auditionFailureKind: null,
      );
    } on LlmException catch (error) {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(
          auditionRunning: false,
          clearAuditionText: true,
          auditionError: error.safeMessage,
          auditionFailureKind: error.kind,
        );
      }
    } catch (_) {
      if (!_disposed && generation == _generation) {
        state = state.copyWith(
          auditionRunning: false,
          clearAuditionText: true,
          auditionError: '试演失败，请稍后重试',
          auditionFailureKind: null,
        );
      }
    }
  }

  /// Validates and persists the draft. Sessions are never modified.
  Future<ConversationRole?> save() async {
    if (state.saving) {
      return null;
    }
    final draft = _refreshAutomaticPrompt(state.draft);
    final issues = _validationIssues(draft);
    if (issues.isNotEmpty) {
      state = state.copyWith(
        draft: draft,
        validationIssues: issues,
        showValidationErrors: true,
        saveError: issues.first.message,
        saveFailure: ConversationRoleSaveFailure.validation,
        isDirty: _isDirty(draft),
      );
      return null;
    }
    state = state.copyWith(
      draft: draft,
      saving: true,
      validationIssues: const [],
      showValidationErrors: false,
      saveError: null,
      saveFailure: null,
      isDirty: _isDirty(draft),
    );
    try {
      final role = await _persistDraft(draft);
      final savedDraft = draft.copyWith(
        roleId: role.id,
        templateId: role.templateId,
        name: role.name,
        tagline: role.tagline,
        directorPrompt: role.directorPrompt,
        directorFields: role.directorFields,
      );
      _baselineDraft = savedDraft;
      final currentDraft = state.draft;
      final nextDraft = currentDraft.hasSameContentAs(draft)
          ? savedDraft
          : currentDraft.copyWith(roleId: role.id);
      state = state.copyWith(
        saving: false,
        draft: nextDraft,
        validationIssues: _validationIssues(nextDraft),
        saveError: null,
        saveFailure: null,
        isDirty: !nextDraft.hasSameContentAs(savedDraft),
      );
      return role;
    } on ArgumentError catch (error) {
      final currentDraft = state.draft;
      state = state.copyWith(
        saving: false,
        saveError: error.message?.toString() ?? '保存失败，请检查输入',
        validationIssues: _validationIssues(currentDraft),
        saveFailure: ConversationRoleSaveFailure.persistence,
        isDirty: _isDirty(currentDraft),
      );
      return null;
    } catch (_) {
      final currentDraft = state.draft;
      state = state.copyWith(
        saving: false,
        saveError: '保存失败，请稍后重试',
        validationIssues: _validationIssues(currentDraft),
        saveFailure: ConversationRoleSaveFailure.persistence,
        isDirty: _isDirty(currentDraft),
      );
      return null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }

  List<ConversationRoleValidationIssue> _validationIssues(
    ConversationRoleDraft draft,
  ) {
    final issues = <ConversationRoleValidationIssue>[];
    final name = draft.name.trim();
    final tagline = draft.tagline.trim();
    final identity = draft.directorFields.identity.trim();
    final expressionStyle = draft.directorFields.expressionStyle.trim();
    final directorPrompt = draft.directorPrompt.trim();

    if (name.isEmpty) {
      issues.add(
        const ConversationRoleValidationIssue(
          field: ConversationRoleField.name,
          message: '请填写角色名称',
        ),
      );
    } else if (name.runes.length > ConversationRoleLimits.nameRunes) {
      issues.add(
        const ConversationRoleValidationIssue(
          field: ConversationRoleField.name,
          message: '角色名称不能超过 40 个字符',
        ),
      );
    }

    if (tagline.runes.length > ConversationRoleLimits.taglineRunes) {
      issues.add(
        const ConversationRoleValidationIssue(
          field: ConversationRoleField.tagline,
          message: '一句话简介不能超过 80 个字符',
        ),
      );
    }

    if (identity.isEmpty) {
      issues.add(
        const ConversationRoleValidationIssue(
          field: ConversationRoleField.identity,
          message: '请填写角色身份',
        ),
      );
    }

    if (draft.directorFields.stylePresetId.trim() == customStyleTemplateId &&
        expressionStyle.isEmpty) {
      issues.add(
        const ConversationRoleValidationIssue(
          field: ConversationRoleField.expressionStyle,
          message: '自定义风格的表达方式不能为空',
        ),
      );
    }

    final oversizedSettingsLabel = firstOversizedDirectorFieldsTextLabel(
      draft.directorFields,
    );
    if (oversizedSettingsLabel != null) {
      final field = switch (oversizedSettingsLabel) {
        '角色身份' => ConversationRoleField.identity,
        '表达方式' => ConversationRoleField.expressionStyle,
        _ => ConversationRoleField.advancedSettings,
      };
      issues.add(
        ConversationRoleValidationIssue(
          field: field,
          message: '“$oversizedSettingsLabel”不能超过 300 个字符',
        ),
      );
    }

    if (directorPrompt.isEmpty) {
      issues.add(
        const ConversationRoleValidationIssue(
          field: ConversationRoleField.directorPrompt,
          message: '完整提示词不能为空',
        ),
      );
    } else if (directorPrompt.runes.length >
        ConversationRoleLimits.directorPromptRunes) {
      issues.add(
        const ConversationRoleValidationIssue(
          field: ConversationRoleField.directorPrompt,
          message: '完整提示词不能超过 1200 个字符',
        ),
      );
    }

    return issues;
  }

  Future<ConversationRole> _persistDraft(ConversationRoleDraft draft) {
    final repositoryDraft = role_repo.ConversationRoleDraft(
      name: draft.name.trim(),
      tagline: draft.tagline.trim(),
      templateId: draft.templateId.trim(),
      directorPrompt: draft.directorPrompt.trim(),
      directorFields: draft.directorFields,
    );
    final roleId = draft.roleId;
    if (roleId == null) {
      return _repository.createRole(space, repositoryDraft);
    }
    return _repository.updateRole(space, roleId, repositoryDraft);
  }
}
