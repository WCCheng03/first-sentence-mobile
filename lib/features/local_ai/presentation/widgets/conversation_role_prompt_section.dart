import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme.dart';
import '../../domain/conversation_role.dart';
import 'conversation_role_progressive_section.dart';

/// Editable compiled prompt kept in a collapsed disclosure with live state.
class ConversationRolePromptSection extends StatefulWidget {
  const ConversationRolePromptSection({
    super.key,
    required this.prompt,
    required this.manuallyEdited,
    required this.stale,
    required this.error,
    required this.onChanged,
    required this.onRegenerate,
    required this.focusNode,
    this.controller,
  });

  final String prompt;
  final bool manuallyEdited;
  final bool stale;
  final String? error;
  final ValueChanged<String> onChanged;
  final VoidCallback onRegenerate;
  final FocusNode focusNode;

  // The task-level public API predates Flutter's ExpansibleController rename.
  // ignore: deprecated_member_use
  final ExpansionTileController? controller;

  @override
  State<ConversationRolePromptSection> createState() =>
      _ConversationRolePromptSectionState();
}

class _ConversationRolePromptSectionState
    extends State<ConversationRolePromptSection> {
  late final TextEditingController _textController;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: widget.prompt);
    widget.focusNode.addListener(_handleFocusChange);
  }

  @override
  void didUpdateWidget(ConversationRolePromptSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_handleFocusChange);
      widget.focusNode.addListener(_handleFocusChange);
    }
    _syncFromPrompt();
  }

  void _handleFocusChange() {
    if (!widget.focusNode.hasFocus) {
      _syncFromPrompt();
    }
  }

  /// External prompt changes never move the cursor while the field is active.
  void _syncFromPrompt() {
    if (widget.focusNode.hasFocus || _textController.text == widget.prompt) {
      return;
    }
    _textController.value = TextEditingValue(
      text: widget.prompt,
      selection: TextSelection.collapsed(offset: widget.prompt.length),
    );
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_handleFocusChange);
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final summary = widget.stale
        ? '与上方设定不同步'
        : widget.manuallyEdited
        ? '已手动编辑'
        : '自动生成';

    return ConversationRoleProgressiveSection(
      tileKey: const Key('role-prompt-tile'),
      title: '完整提示词',
      summary: summary,
      controller: widget.controller,
      children: [
        Text(
          '可直接编辑；根据角色设定重新生成会覆盖这里的修改。',
          style: AppType.caption.copyWith(color: tokens.inkSoft),
        ),
        if (widget.stale) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            '当前完整提示词与上方角色设定不同步，重新生成会覆盖手动修改。',
            style: AppType.caption.copyWith(color: tokens.amberText),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            OutlinedButton.icon(
              key: const Key('director-regenerate'),
              onPressed: widget.onRegenerate,
              icon: const Icon(Icons.refresh),
              label: const Text('根据上方重新生成'),
            ),
            if (widget.prompt.trim().isEmpty)
              TextButton.icon(
                key: const Key('director-restore'),
                onPressed: widget.onRegenerate,
                icon: const Icon(Icons.auto_fix_high),
                label: const Text('恢复自动生成'),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        TextField(
          key: const Key('director-prompt'),
          controller: _textController,
          focusNode: widget.focusNode,
          minLines: 6,
          maxLines: 12,
          maxLength: ConversationRoleLimits.directorPromptRunes,
          maxLengthEnforcement: MaxLengthEnforcement.none,
          decoration: InputDecoration(
            alignLabelWithHint: true,
            hintText: '导演提示词',
            errorText: widget.error,
          ),
          onChanged: widget.onChanged,
        ),
      ],
    );
  }
}
