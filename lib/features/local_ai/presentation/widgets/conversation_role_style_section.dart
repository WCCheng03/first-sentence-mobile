import 'package:flutter/material.dart';

import '../../../../core/theme.dart';
import '../../../../core/ui/app_card.dart';
import '../../domain/conversation_role.dart';
import '../../domain/conversation_style.dart';

/// Structured text-role style controls shared by role creation and editing.
///
/// A preset is only a starting point. Every value remains editable on the
/// current role draft and is persisted with that role.
class ConversationRoleStyleSection extends StatefulWidget {
  const ConversationRoleStyleSection({
    super.key,
    required this.fields,
    required this.onChanged,
    this.showPresetSelector = true,
    this.embedded = false,
    this.expressionFocusNode,
    this.expressionError,
  });

  const ConversationRoleStyleSection.embedded({
    super.key,
    required this.fields,
    required this.onChanged,
    this.showPresetSelector = true,
    this.expressionFocusNode,
    this.expressionError,
  }) : embedded = true;

  final DirectorFields fields;
  final ValueChanged<DirectorFields> onChanged;
  final bool showPresetSelector;
  final bool embedded;
  final FocusNode? expressionFocusNode;
  final String? expressionError;

  @override
  State<ConversationRoleStyleSection> createState() =>
      _ConversationRoleStyleSectionState();
}

class _ConversationRoleStyleSectionState
    extends State<ConversationRoleStyleSection> {
  late final TextEditingController _expressionStyle;
  late final TextEditingController _relationship;
  late final TextEditingController _personality;
  late final TextEditingController _tone;
  late final TextEditingController _correctionNote;
  late final TextEditingController _boundaries;
  int _presetFieldVersion = 0;

  @override
  void initState() {
    super.initState();
    _expressionStyle = TextEditingController(
      text: widget.fields.expressionStyle,
    );
    _relationship = TextEditingController(text: widget.fields.relationship);
    _personality = TextEditingController(text: widget.fields.personality);
    _tone = TextEditingController(text: widget.fields.tone);
    _correctionNote = TextEditingController(text: widget.fields.correctionNote);
    _boundaries = TextEditingController(text: widget.fields.boundaries);
  }

  @override
  void didUpdateWidget(covariant ConversationRoleStyleSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(_expressionStyle, widget.fields.expressionStyle);
    _sync(_relationship, widget.fields.relationship);
    _sync(_personality, widget.fields.personality);
    _sync(_tone, widget.fields.tone);
    _sync(_correctionNote, widget.fields.correctionNote);
    _sync(_boundaries, widget.fields.boundaries);
  }

  void _sync(TextEditingController controller, String value) {
    if (controller.text != value) {
      controller.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    }
  }

  @override
  void dispose() {
    _expressionStyle.dispose();
    _relationship.dispose();
    _personality.dispose();
    _tone.dispose();
    _correctionNote.dispose();
    _boundaries.dispose();
    super.dispose();
  }

  DirectorFields _with({
    String? stylePresetId,
    String? expressionStyle,
    String? relationship,
    String? personality,
    String? tone,
    RoleResponseLength? responseLength,
    RoleInitiative? initiative,
    RoleFollowUp? followUp,
    RoleHumor? humor,
    RoleCorrection? correction,
    String? correctionNote,
    String? boundaries,
  }) {
    final fields = widget.fields;
    return DirectorFields(
      identity: fields.identity,
      stylePresetId: stylePresetId ?? fields.stylePresetId,
      expressionStyle: expressionStyle ?? fields.expressionStyle,
      relationship: relationship ?? fields.relationship,
      personality: personality ?? fields.personality,
      tone: tone ?? fields.tone,
      responseLength: responseLength ?? fields.responseLength,
      initiative: initiative ?? fields.initiative,
      followUp: followUp ?? fields.followUp,
      humor: humor ?? fields.humor,
      correction: correction ?? fields.correction,
      correctionNote: correctionNote ?? fields.correctionNote,
      boundaries: boundaries ?? fields.boundaries,
      speechHabits: fields.speechHabits,
      performance: fields.performance,
      languagePractice: fields.languagePractice,
      conversationStyle: fields.conversationStyle,
      userBrief: fields.userBrief,
    );
  }

  Future<void> _selectPreset(String? styleId) async {
    if (styleId == null || styleId == widget.fields.stylePresetId) {
      return;
    }
    if (styleId == customStyleTemplateId) {
      // Custom is a mode change, not a destructive replacement. Keep every
      // current field so the user can refine the preset they already chose.
      widget.onChanged(_with(stylePresetId: customStyleTemplateId));
      return;
    }
    final template = conversationStyleTemplateById(styleId);
    if (template == null) {
      return;
    }

    final currentPreset = conversationStyleTemplateById(
      widget.fields.stylePresetId,
    );
    final currentPresetId = currentPreset?.id ?? customStyleTemplateId;
    if (_isPresetCustomized(currentPresetId)) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('替换当前风格设置？'),
          content: const Text('当前表达方式或互动设置已被调整，切换预设会覆盖这些内容。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('替换'),
            ),
          ],
        ),
      );
      if (!mounted) {
        return;
      }
      if (replace != true) {
        setState(() => _presetFieldVersion++);
        return;
      }
    }

    widget.onChanged(
      applyConversationStylePreset(fields: widget.fields, style: template),
    );
  }

  bool _isPresetCustomized(String selectedPreset) {
    if (selectedPreset == customStyleTemplateId) {
      return true;
    }
    final template = conversationStyleTemplateById(selectedPreset);
    if (template == null) {
      return false;
    }
    final fields = widget.fields;
    return fields.expressionStyle != template.prompt ||
        fields.relationship.trim().isNotEmpty ||
        fields.personality.trim().isNotEmpty ||
        fields.tone.trim().isNotEmpty ||
        fields.responseLength != template.responseLength ||
        fields.initiative != template.initiative ||
        fields.followUp != template.followUp ||
        fields.humor != template.humor ||
        fields.correction != template.correction ||
        fields.correctionNote.trim().isNotEmpty ||
        fields.boundaries.trim().isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final presetIds = {
      for (final style in conversationStyleTemplates) style.id,
      customStyleTemplateId,
    };
    final selectedPreset = presetIds.contains(widget.fields.stylePresetId)
        ? widget.fields.stylePresetId
        : customStyleTemplateId;
    final styleCustomized = _isPresetCustomized(selectedPreset);
    final styleStatus = selectedPreset == customStyleTemplateId
        ? '自定义风格'
        : '风格已调整';

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!widget.embedded) ...[
          Text('风格设定', style: AppType.headline.copyWith(color: tokens.ink)),
          const SizedBox(height: AppSpacing.xs),
          Text(
            '选一个起点，再按这个角色的实际相处方式调整。',
            style: AppType.caption.copyWith(color: tokens.inkSoft),
          ),
        ],
        if (widget.showPresetSelector) ...[
          const SizedBox(height: AppSpacing.md),
          KeyedSubtree(
            key: ValueKey(_presetFieldVersion),
            child: DropdownButtonFormField<String>(
              key: const Key('role-style-preset'),
              initialValue: selectedPreset,
              decoration: const InputDecoration(labelText: '风格起点'),
              items: [
                for (final style in conversationStyleTemplates)
                  DropdownMenuItem(value: style.id, child: Text(style.title)),
                const DropdownMenuItem(
                  value: customStyleTemplateId,
                  child: Text('自定义风格'),
                ),
              ],
              onChanged: _selectPreset,
            ),
          ),
          if (styleCustomized) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              styleStatus,
              key: const Key('role-style-customized'),
              style: AppType.caption.copyWith(color: tokens.primary),
            ),
          ],
        ],
        const SizedBox(height: AppSpacing.lg),
        _GroupTitle('表达方式'),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '表达方式只影响文字回复，不代表声音表演。',
          key: const Key('role-text-only-style-note'),
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        const SizedBox(height: AppSpacing.sm),
        TextFormField(
          key: const Key('role-expression-style'),
          controller: _expressionStyle,
          focusNode: widget.expressionFocusNode,
          minLines: 3,
          maxLines: 6,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: InputDecoration(
            labelText: '表达方式',
            alignLabelWithHint: true,
            hintText: '例如：先接住对方，再给一个具体表达',
            errorText: widget.expressionError,
          ),
          onChanged: (value) => widget.onChanged(_with(expressionStyle: value)),
        ),
        TextFormField(
          key: const Key('role-relationship'),
          controller: _relationship,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '与用户的关系',
            alignLabelWithHint: true,
            hintText: '例如：认识多年的朋友，彼此说话直接',
          ),
          onChanged: (value) => widget.onChanged(_with(relationship: value)),
        ),
        TextFormField(
          key: const Key('role-personality'),
          controller: _personality,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '性格',
            alignLabelWithHint: true,
            hintText: '例如：耐心、好奇，不急着下判断',
          ),
          onChanged: (value) => widget.onChanged(_with(personality: value)),
        ),
        TextFormField(
          key: const Key('role-tone'),
          controller: _tone,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '整体语气',
            alignLabelWithHint: true,
            hintText: '例如：自然、克制，先接住对方再表达判断',
          ),
          onChanged: (value) => widget.onChanged(_with(tone: value)),
        ),
        const SizedBox(height: AppSpacing.sm),
        _GroupTitle('互动节奏'),
        const SizedBox(height: AppSpacing.sm),
        DropdownButtonFormField<RoleResponseLength>(
          key: const Key('role-response-length'),
          initialValue: widget.fields.responseLength,
          decoration: const InputDecoration(labelText: '回复长度'),
          items: [
            for (final value in RoleResponseLength.values)
              DropdownMenuItem(value: value, child: Text(value.label)),
          ],
          onChanged: (value) {
            if (value != null) {
              widget.onChanged(_with(responseLength: value));
            }
          },
        ),
        const SizedBox(height: AppSpacing.md),
        DropdownButtonFormField<RoleInitiative>(
          key: const Key('role-initiative'),
          initialValue: widget.fields.initiative,
          decoration: const InputDecoration(labelText: '主动程度'),
          items: [
            for (final value in RoleInitiative.values)
              DropdownMenuItem(value: value, child: Text(value.label)),
          ],
          onChanged: (value) {
            if (value != null) {
              widget.onChanged(_with(initiative: value));
            }
          },
        ),
        const SizedBox(height: AppSpacing.md),
        DropdownButtonFormField<RoleFollowUp>(
          key: const Key('role-follow-up'),
          initialValue: widget.fields.followUp,
          decoration: const InputDecoration(labelText: '追问频率'),
          items: [
            for (final value in RoleFollowUp.values)
              DropdownMenuItem(value: value, child: Text(value.label)),
          ],
          onChanged: (value) {
            if (value != null) {
              widget.onChanged(_with(followUp: value));
            }
          },
        ),
        const SizedBox(height: AppSpacing.md),
        DropdownButtonFormField<RoleHumor>(
          key: const Key('role-humor'),
          initialValue: widget.fields.humor,
          decoration: const InputDecoration(labelText: '幽默程度'),
          items: [
            for (final value in RoleHumor.values)
              DropdownMenuItem(value: value, child: Text(value.label)),
          ],
          onChanged: (value) {
            if (value != null) {
              widget.onChanged(_with(humor: value));
            }
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        _GroupTitle('纠错与边界'),
        const SizedBox(height: AppSpacing.sm),
        DropdownButtonFormField<RoleCorrection>(
          key: const Key('role-correction'),
          initialValue: widget.fields.correction,
          decoration: const InputDecoration(labelText: '纠错方式'),
          items: [
            for (final value in RoleCorrection.values)
              DropdownMenuItem(value: value, child: Text(value.label)),
          ],
          onChanged: (value) {
            if (value != null) {
              widget.onChanged(_with(correction: value));
            }
          },
        ),
        const SizedBox(height: AppSpacing.md),
        TextFormField(
          key: const Key('role-correction-note'),
          controller: _correctionNote,
          minLines: 2,
          maxLines: 4,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '纠错补充',
            alignLabelWithHint: true,
            hintText: '例如：只在影响理解时纠正',
          ),
          onChanged: (value) => widget.onChanged(_with(correctionNote: value)),
        ),
        TextFormField(
          key: const Key('role-boundaries'),
          controller: _boundaries,
          minLines: 2,
          maxLines: 5,
          maxLength: ConversationRoleLimits.advancedTextRunes,
          decoration: const InputDecoration(
            labelText: '表达边界',
            alignLabelWithHint: true,
            hintText: '例如：不拿隐私、身份和外貌开玩笑',
          ),
          onChanged: (value) => widget.onChanged(_with(boundaries: value)),
        ),
      ],
    );
    return widget.embedded ? content : AppCard(child: content);
  }
}

class _GroupTitle extends StatelessWidget {
  const _GroupTitle(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: AppType.label.copyWith(color: context.tokens.inkSoft),
    );
  }
}
